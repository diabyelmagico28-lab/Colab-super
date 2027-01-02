"""Server-managed loopback Ollama daemon & model lifecycle controller."""

import asyncio
import json
import os
import platform
import re
import shutil
import tarfile
import tempfile
import time
import urllib.request
from pathlib import Path, PurePosixPath
from urllib.parse import urlsplit

import aiohttp

from .model_engine_setup import _ReleaseRedirect, _safe_url
from .providers import Provider

_TAG_RE = re.compile(r"^[a-zA-Z0-9._:/-]{1,180}$")
_OLLAMA_LINUX_URL = "https://github.com/ollama/ollama/releases/latest/download/ollama-linux-amd64.tgz"


def validate_ollama_tag(tag: str) -> str:
    """Ensure tag is syntactically safe and refers to a local (non-cloud) model."""
    if not isinstance(tag, str):
        raise ValueError("invalid_ollama_tag")
    value = tag.strip()
    if not value or not _TAG_RE.fullmatch(value) or ".." in value:
        raise ValueError("invalid_ollama_tag")
    if value.lower().endswith((":cloud", "-cloud")):
        raise ValueError("invalid_ollama_tag")
    return value


def _validate_loopback_url(url: str) -> str:
    parts = urlsplit(url)
    if (
        parts.scheme != "http"
        or parts.hostname not in ("127.0.0.1", "localhost")
        or parts.username is not None
        or parts.password is not None
    ):
        raise ValueError("unsafe_ollama_url")
    return url.rstrip("/")


def _extract_ollama_archive(archive: Path, dest: Path) -> Path:
    dest.mkdir(mode=0o700, parents=True, exist_ok=True)
    total = 0
    with tarfile.open(archive, "r:gz") as tar:
        for i, entry in enumerate(tar):
            if i >= 4096:
                raise ValueError("ollama_archive_members")
            p = PurePosixPath(entry.name)
            if not p.parts or p.is_absolute() or ".." in p.parts or "\\" in entry.name:
                raise ValueError("unsafe_ollama_archive_path")
            target = dest.joinpath(*p.parts)
            if entry.isdir():
                target.mkdir(mode=0o700, parents=True, exist_ok=True)
            elif entry.isfile():
                total += entry.size
                if entry.size < 0 or total > 6 * 1024**3:
                    raise ValueError("ollama_archive_expansion")
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                with tar.extractfile(entry) as src, target.open("wb") as out:
                    shutil.copyfileobj(src, out, 1024 * 1024)
                target.chmod(0o700 if entry.mode & 0o100 else 0o600)
            elif entry.issym():
                link = PurePosixPath(entry.linkname)
                if not link.parts or link.is_absolute() or ".." in link.parts or "\\" in entry.linkname:
                    raise ValueError("unsafe_ollama_archive_link")
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                if target.exists() or target.is_symlink():
                    target.unlink()
                target.symlink_to(entry.linkname)
            else:
                raise ValueError("unsupported_ollama_archive_member")
    binary = dest / "bin" / "ollama"
    if not binary.is_file():
        raise ValueError("ollama_binary_missing")
    binary.chmod(0o700)
    return binary


def _stage_ar(status: str) -> str:
    low = status.lower()
    if "manifest" in low:
        return "جارٍ قراءة بيانات النموذج"
    if "verif" in low or "digest" in low:
        return "جارٍ التحقق من البصمة"
    if "writ" in low or "final" in low:
        return "جارٍ الحفظ على قرص السيرفر"
    if "success" in low:
        return "اكتمل التحميل على السيرفر"
    if "pull" in low or "download" in low:
        return "جارٍ سحب طبقات النموذج إلى السيرفر"
    return "جارٍ التنفيذ على السيرفر"


class OllamaRuntime:
    def __init__(self, pool, models_dir: Path, base_url: str | None = None):
        raw_base = base_url or os.getenv("OLLAMA_HOST_URL", "http://127.0.0.1:11434")
        self.base = _validate_loopback_url(raw_base)
        self.pool = pool
        self.models_dir = Path(models_dir)
        self.daemon_models_dir: Path | None = None
        self.process = None
        self.progress: dict = {}
        self.active_model: str | None = None
        self.installed_models: list[dict] = []
        self.running_models: list[dict] = []
        self.running = False
        self.ps_known = False
        self.lease = None
        self.managed_activation = False
        self._last_refresh = 0.0

    def binary_path(self) -> str | None:
        found = shutil.which("ollama")
        if found:
            return found
        private_bin = self.models_dir.parent / "ollama-bin" / "bin" / "ollama"
        if private_bin.is_file():
            return str(private_bin)
        return None

    def snapshot(self) -> dict:
        vram_bytes = sum(int(r.get("sizeVram", 0)) for r in self.running_models)
        return {
            "installed": bool(self.binary_path()),
            "running": self.running,
            "active": self.active_model if self.running and self.ps_known else None,
            "models": list(self.installed_models) if self.running else [],
            "runningModels": list(self.running_models) if self.running and self.ps_known else [],
            "stateKnown": self.running and self.ps_known,
            "vramMiB": vram_bytes // (1024 * 1024),
        }

    async def refresh(self, client, *, force: bool = True) -> dict:
        now = time.monotonic()
        if not force and now - self._last_refresh < 3.0:
            return self.snapshot()
        self._last_refresh = now
        timeout = aiohttp.ClientTimeout(total=2.0, sock_connect=0.5)
        self.ps_known = False
        try:
            async with client.get(
                self.base + "/api/tags", allow_redirects=False, timeout=timeout
            ) as res:
                if res.status != 200:
                    self.running = False
                    return self.snapshot()
                tags_data = await res.json()
            installed = []
            for row in tags_data.get("models") or []:
                if not isinstance(row, dict) or not isinstance(row.get("name"), str):
                    continue
                installed.append(
                    {
                        "name": row["name"],
                        "size": int(row.get("size") or 0),
                        "modifiedAt": str(row.get("modified_at") or ""),
                        "digest": str(row.get("digest") or ""),
                    }
                )
            running_rows = []
            try:
                async with client.get(
                    self.base + "/api/ps", allow_redirects=False, timeout=timeout
                ) as ps_res:
                    if ps_res.status == 200:
                        ps_data = await ps_res.json()
                        self.ps_known = isinstance(ps_data.get("models"), list)
                        for row in ps_data.get("models") or []:
                            if not isinstance(row, dict) or not isinstance(row.get("name"), str):
                                continue
                            running_rows.append(
                                {
                                    "name": row["name"],
                                    "size": int(row.get("size") or 0),
                                    "sizeVram": int(row.get("size_vram") or 0),
                                }
                            )
            except (aiohttp.ClientError, TimeoutError, ValueError, OSError):
                running_rows = []
            self.running = True
            self.installed_models = installed
            self.running_models = running_rows
            if self.ps_known:
                self.active_model = running_rows[0]["name"] if running_rows else None
                if not running_rows and self.lease:
                    self.pool.release(self.lease)
                    self.lease = None
        except (aiohttp.ClientError, TimeoutError, ValueError, OSError):
            self.running = False
            self.running_models = []
        return self.snapshot()

    def _download_and_install_sync(self) -> str:
        if platform.system() != "Linux" or platform.machine() not in ("x86_64", "AMD64"):
            raise ValueError("unsupported_ollama_platform")
        install_dir = self.models_dir.parent / "ollama-bin"
        install_dir.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=".ollama-dl-", dir=install_dir.parent) as tmp:
            archive = Path(tmp) / "ollama-linux-amd64.tgz"
            self.progress = {
                "active": True,
                "stage": "downloading_ollama",
                "stageAr": "جارٍ تنزيل محرك Ollama على السيرفر",
                "received": 0,
                "size": 0,
                "percent": 0,
                "speed": 0,
                "etaSeconds": None,
                "digest": "",
            }
            opener = urllib.request.build_opener(_ReleaseRedirect())
            req = urllib.request.Request(
                _OLLAMA_LINUX_URL,
                headers={"User-Agent": "ColabSuper-ollama-setup", "Accept-Encoding": "identity"},
            )
            t0 = time.monotonic()
            received = 0
            with opener.open(req, timeout=120) as resp, archive.open("xb") as out:
                if resp.status != 200 or not _safe_url(resp.geturl()):
                    raise ValueError("ollama_download_failed")
                total = int(resp.headers.get("Content-Length") or 0)
                while chunk := resp.read(1024 * 1024):
                    received += len(chunk)
                    out.write(chunk)
                    elapsed = max(0.05, time.monotonic() - t0)
                    speed = int(received / elapsed)
                    pct = int(received * 100 / total) if total > 0 else 0
                    eta = int((total - received) / speed) if total > 0 and speed > 0 else None
                    self.progress.update(
                        received=received,
                        size=total,
                        percent=min(pct, 100),
                        speed=speed,
                        etaSeconds=eta,
                    )
            self.progress.update(
                stage="extracting_ollama",
                stageAr="جارٍ تثبيت محرك Ollama على السيرفر",
                percent=100,
            )
            binary = _extract_ollama_archive(archive, install_dir)
            return str(binary)

    async def setup(self, client, on_stage=None):
        snap = await self.refresh(client, force=True)
        if snap["running"]:
            return snap
        binary = self.binary_path()
        if not binary:
            if on_stage:
                on_stage("downloading_ollama", "جارٍ تنزيل محرك Ollama على السيرفر")
            binary = await asyncio.to_thread(self._download_and_install_sync)
        if on_stage:
            on_stage("starting_ollama", "جارٍ تشغيل خادم Ollama المحلي")
        self.models_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        parsed = urlsplit(self.base)
        host_port = f"{parsed.hostname}:{parsed.port or 11434}"
        env = {k: os.environ[k] for k in ("PATH", "HOME", "LD_LIBRARY_PATH", "CUDA_VISIBLE_DEVICES") if k in os.environ}
        env.update(
            OLLAMA_HOST=host_port,
            OLLAMA_MODELS=str(self.models_dir),
            OLLAMA_SCHED_SPREAD="1",
            OLLAMA_FLASH_ATTENTION="1",
            OLLAMA_KEEP_ALIVE="10m",
        )
        self.daemon_models_dir = self.models_dir
        self.process = await asyncio.create_subprocess_exec(
            binary,
            "serve",
            env=env,
            stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL,
        )
        for _ in range(60):
            if self.process.returncode is not None:
                raise ValueError("ollama_start_failed")
            snap = await self.refresh(client, force=True)
            if snap["running"]:
                self.progress = {}
                return snap
            await asyncio.sleep(0.5)
        raise ValueError("ollama_start_failed")

    async def pull(self, tag: str, client, *, expected_size=None):
        tag = validate_ollama_tag(tag)
        self.progress = {
            "active": True,
            "stage": "pulling",
            "stageAr": "جارٍ الاتصال بمكتبة Ollama",
            "received": 0,
            "size": 0,
            "percent": 0,
            "speed": 0,
            "etaSeconds": None,
            "digest": "",
        }
        started = time.monotonic()
        last_bytes = 0
        succeeded = False
        completed_layers = {}
        timeout = aiohttp.ClientTimeout(total=None, sock_connect=20, sock_read=120)
        try:
            async with client.post(
                self.base + "/api/pull",
                json={"name": tag, "stream": True},
                allow_redirects=False,
                timeout=timeout,
            ) as resp:
                if resp.status != 200:
                    raise ValueError("ollama_pull_failed")
                async for raw in resp.content:
                    line = raw.decode(errors="replace").strip()
                    if not line:
                        continue
                    try:
                        event = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(event, dict):
                        continue
                    if event.get("error"):
                        raise ValueError("ollama_pull_failed")
                    status = str(event.get("status") or "")
                    succeeded = succeeded or status.strip().lower() == "success"
                    completed = int(event.get("completed") or 0)
                    total = int(event.get("total") or 0)
                    digest = str(event.get("digest") or "")
                    if total > 0 and digest:
                        completed_layers[digest] = min(total, max(completed, completed_layers.get(digest, 0)))
                    if expected_size and digest:
                        completed = min(expected_size, sum(completed_layers.values()))
                        total = expected_size
                    if completed > 0:
                        elapsed = max(0.05, time.monotonic() - started)
                        speed = int(completed / elapsed) if completed >= last_bytes else self.progress.get("speed", 0)
                        last_bytes = completed
                    else:
                        speed = self.progress.get("speed", 0)
                    if total > 0:
                        pct = min(100, int(completed * 100 / total))
                        eta = int((total - completed) / speed) if speed > 0 and total > completed else 0
                    else:
                        pct = 100 if "success" in status.lower() else self.progress.get("percent", 0)
                        eta = None
                    self.progress = {
                        "active": True,
                        "stage": "verifying" if "verif" in status.lower() else "downloading",
                        "stageAr": _stage_ar(status),
                        "received": completed if total > 0 else self.progress.get("received", 0),
                        "size": total if total > 0 else self.progress.get("size", 0),
                        "percent": pct,
                        "speed": speed,
                        "etaSeconds": eta,
                        "digest": digest,
                    }
            if not succeeded:
                raise ValueError("ollama_pull_failed")
            snap = await self.refresh(client, force=True)
            if not snap["running"] or not any(
                r["name"] == tag or r["name"] == tag + ":latest" or r["name"] + ":latest" == tag
                for r in snap["models"]
            ):
                raise ValueError("ollama_pull_failed")
            if expected_size:
                self.progress.update(received=expected_size, size=expected_size)
            self.progress["percent"] = 100
            self.progress["stage"] = "done"
            self.progress["stageAr"] = "اكتمل التحميل على السيرفر"
        except asyncio.CancelledError:
            self.progress = {}
            raise
        except Exception:
            self.progress = {}
            raise

    async def start(self, tag: str, client, jobs, *, allowed=None):
        tag = validate_ollama_tag(tag)
        snap = await self.refresh(client, force=True)
        if not snap["running"] or not snap["stateKnown"]:
            raise ValueError("ollama_not_running")
        cards = set(self.pool.cards)
        # An independently running daemon controls its CUDA placement. Until it
        # supports per-request device restrictions, never start it when another
        # role has excluded/reserved a device on this host.
        if not cards or (allowed is not None and cards - set(allowed)) or self.pool.occupied() or snap["runningModels"]:
            raise ValueError("insufficient_vram")
        self.lease = self.pool.acquire(sorted(cards), duration=float("inf"))
        provider = Provider("ollama", "", tag)
        provider.base = self.base + "/api"
        provider.keep_alive = "10m"
        attempted = False
        try:
            await provider.verify(client)
            timeout = aiohttp.ClientTimeout(total=180)
            attempted = True
            async with client.post(
                self.base + "/api/generate",
                json={"model": tag, "prompt": "", "keep_alive": "10m", "stream": False,
                      "options": {"num_ctx": 4096}},
                allow_redirects=False,
                timeout=timeout,
            ) as resp:
                if resp.status != 200 or (await resp.json()).get("done") is not True:
                    raise ValueError("ollama_start_failed")
            snap = await self.refresh(client, force=True)
            running = next((r for r in snap["runningModels"] if
                            r["name"] == tag or r["name"] == tag + ":latest" or r["name"] + ":latest" == tag), None)
            if (not snap["stateKnown"] or not running or running["size"] <= 0
                    or running["sizeVram"] < running["size"]
                    or self.lease not in self.pool.claims):
                raise ValueError("gpu_offload_unverified")
            provider.devices = sorted(cards)
            self.active_model = running["name"]
            self.managed_activation = True
            jobs.providers["ollama"] = provider
            jobs.locks.setdefault("ollama", asyncio.Lock())
            self.pool.publish("ollama", jobs.describe(provider))
        except BaseException:
            provider.verified = False
            if attempted:
                # A lost result is not proof that GPU memory was released.
                try:
                    await self.unload(client, jobs)
                except (ValueError, OSError, aiohttp.ClientError, TimeoutError):
                    pass
            elif self.lease:
                self.pool.release(self.lease)
                self.lease = None
            raise

    async def unload(self, client, jobs):
        snap = await self.refresh(client, force=True)
        if not snap["running"] or not snap["stateKnown"]:
            if self.lease:
                raise ValueError("ollama_stop_failed")
            return
        names = {r["name"] for r in snap["runningModels"]}
        if self.active_model:
            names.add(self.active_model)
        timeout = aiohttp.ClientTimeout(total=30)
        for name in sorted(names):
            async with client.post(
                self.base + "/api/generate",
                json={"model": name, "prompt": "", "keep_alive": 0, "stream": False},
                allow_redirects=False,
                timeout=timeout,
            ) as resp:
                if resp.status != 200:
                    raise ValueError("ollama_stop_failed")
        snap = await self.refresh(client, force=True)
        if not snap["stateKnown"] or snap["runningModels"]:
            raise ValueError("ollama_stop_failed")
        self.active_model = None
        self.managed_activation = False
        if self.lease:
            self.pool.release(self.lease)
            self.lease = None
        provider = jobs.providers.get("ollama")
        if provider is not None:
            provider.verified = False
            provider.devices = []
            self.pool.publish("ollama", jobs.describe(provider))

    async def delete(self, tag: str, client, jobs):
        tag = validate_ollama_tag(tag)
        if self.active_model == tag:
            await self.unload(client, jobs)
        timeout = aiohttp.ClientTimeout(total=30)
        async with client.delete(
            self.base + "/api/delete",
            json={"name": tag},
            allow_redirects=False,
            timeout=timeout,
        ) as resp:
            if resp.status not in (200, 404):
                raise ValueError("ollama_delete_failed")
        await self.refresh(client, force=True)

    async def close(self):
        if self.process and self.process.returncode is None:
            try:
                self.process.terminate()
                await asyncio.wait_for(self.process.wait(), 6)
            except TimeoutError:
                self.process.kill()
                await self.process.wait()
            except ProcessLookupError:
                await self.process.wait()
        self.process = None

"""Server-managed, revision-pinned GGUF files. No client-supplied paths or executables."""

import asyncio
import hashlib
import os
import re
import secrets
import shutil
import socket
import time
from pathlib import Path
from contextlib import asynccontextmanager
from urllib.parse import urljoin, urlsplit

import aiohttp

from .providers import Provider
from .chat_stream import stream_text


_HF_DOWNLOAD_HOSTS = {
    "huggingface.co",
    "cas-bridge.xethub.hf.co",
    "cdn-lfs.huggingface.co",
    "cdn-lfs-us-1.hf.co",
    "cdn-lfs.hf.co",
    "cdn-lfs-eu-1.hf.co",
    "us.aws.cdn.hf.co", # Observed official Hugging Face signed asset redirect.
    "us.gcp.cdn.hf.co", # Official GCP CDN, observed from Colab; exact host only.
}


def _trusted_model_url(url):
    try:
        p = urlsplit(url)
        return (p.scheme == "https" and p.hostname in _HF_DOWNLOAD_HOSTS
                and p.username is None and p.password is None and p.port in (None, 443)
                and not p.fragment and not re.search(r"[\s\\]", url))
    except ValueError:
        return False


@asynccontextmanager
async def _model_response(client, url, headers, timeout):
    # The model repository and revision are manifest-pinned. Follow only
    # known HTTPS model-CDN redirects, never private/local destinations.
    for _ in range(5):
        if not _trusted_model_url(url):
            raise ValueError("unsafe_model_redirect")
        async with client.get(url, headers=headers, timeout=timeout, allow_redirects=False) as response:
            if response.status in (301, 302, 303, 307, 308):
                location = response.headers.get("Location")
                if not location:
                    raise ValueError("download_failed")
                url = urljoin(url, location)
                continue
            yield response
            return
    raise ValueError("download_failed")


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def allocation(pool, entry, allowed=None):
    needed = (
        sum(f["size"] for f in entry["files"]) + entry["context"] * entry["kvBytesPerToken"]
    ) / 2**20 + entry["overheadMiB"]
    free = sorted(
        (
            (c["freeMiB"] - c["totalMiB"] * 0.15, i)
            for i, c in pool.cards.items()
            if i not in pool.occupied() and (allowed is None or i in allowed)
        ),
        reverse=True,
    )
    selected = {}
    for size, index in free:
        if size <= 0:
            continue
        selected[index] = int(size)
        if sum(selected.values()) >= needed:
            return selected
    raise ValueError("insufficient_vram")


class Catalog:
    def __init__(self, root, entries):
        self.root = root
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.entries = {}
        self.speed = {}
        for e in entries:
            if (
                not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", e["id"])
                or e["id"] in self.entries
                or not re.fullmatch(r"[\w-]+/[\w.-]+", e["repo"])
                or ".." in e["repo"]
                or not re.fullmatch("[0-9a-f]{40}", e["revision"])
                or not e["license"]
                or not e["files"]
                or e["context"] < 2048
                or e["kvBytesPerToken"] <= 0
                or e["overheadMiB"] <= 0
            ):
                raise ValueError("invalid_manifest")
            for i, f in enumerate(e["files"]):
                if (
                    not re.fullmatch(r"[\w-][\w.-]*\.gguf", f["name"])
                    or ".." in f["name"]
                    or f["size"] <= 4
                    or not re.fullmatch("[0-9a-f]{64}", f["sha256"])
                ):
                    raise ValueError("invalid_file")
                match = re.fullmatch(r"(.+)-(\d{5})-of-(\d{5})\.gguf", f["name"])
                if len(e["files"]) > 1 or match:
                    if (
                        not match
                        or int(match[2]) != i + 1
                        or int(match[3]) != len(e["files"])
                        or match[1] != e["files"][0]["name"][:-20]
                    ):
                        raise ValueError("incomplete_shards")
            self.entries[e["id"]] = e

    def path(self, e, i):
        folder = self.root / e["id"] / e["revision"]
        if folder.parent.is_symlink() or folder.is_symlink():
            raise ValueError("unsafe_directory")
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        file = folder / e["files"][i]["name"]
        if file.is_symlink() or file.with_suffix(".part").is_symlink():
            raise ValueError("unsafe_file")
        return file

    def verify(self, e):
        for i, f in enumerate(e["files"]):
            self.check(self.path(e, i), f)

    @staticmethod
    def check(file, f):
        with file.open("rb") as src:
            if src.read(4) != b"GGUF" or file.stat().st_size != f["size"] or digest(file) != f["sha256"]:
                raise ValueError("checksum_mismatch")

    def status(self, e):
        size = sum(f["size"] for f in e["files"])
        current = 0
        complete = True
        for i in range(len(e["files"])):
            file = self.path(e, i)
            if not file.exists() or file.stat().st_size != e["files"][i]["size"]:
                complete = False
                file = file.with_suffix(".part")
            if file.exists():
                current += file.stat().st_size
        return dict(size=size, received=current, present=complete, speed=self.speed.get(e["id"], 0))

    def delete(self, e):
        for i in range(len(e["files"])):
            path = self.path(e, i)
            for item in (path, path.with_suffix(".part")):
                item.unlink(missing_ok=True)

    async def download(self, e, client):
        state = self.status(e)
        if shutil.disk_usage(self.root).free < state["size"] - state["received"] + 2**26:
            raise ValueError("insufficient_disk")
        for i, f in enumerate(e["files"]):
            file = self.path(e, i)
            if file.exists() and file.stat().st_size == f["size"]:
                await asyncio.to_thread(self.check, file, f)
                continue
            temp = file.with_suffix(".part")
            offset = temp.stat().st_size if temp.exists() else 0
            if offset < f["size"]:
                url = f"https://huggingface.co/{e['repo']}/resolve/{e['revision']}/{f['name']}"
                headers = {"Accept-Encoding": "identity", "Range": f"bytes={offset}-"}
                timeout = aiohttp.ClientTimeout(total=None, sock_connect=20, sock_read=90)
                async with _model_response(client, url, headers, timeout) as r:
                    if r.status == 200:
                        offset = 0
                    elif r.status == 206:
                        match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", r.headers.get("Content-Range", ""))
                        if not match or int(match[1]) != offset or int(match[3]) != f["size"] or not offset <= int(match[2]) < f["size"]:
                            raise ValueError("download_failed")
                    else:
                        raise ValueError("download_failed")
                    size = offset
                    start = time.monotonic()
                    with temp.open("ab" if offset else "wb") as out:
                        async for block in r.content.iter_chunked(512 * 1024):
                            size += len(block)
                            if size > f["size"]:
                                raise ValueError("unexpected_size")
                            out.write(block)
                            self.speed[e["id"]] = int((size - offset) / max(0.01, time.monotonic() - start))
            # A short response may end cleanly at a proxy. Resume that prefix
            # later, but never install any file until the entire digest matches.
            if temp.stat().st_size < f["size"]:
                raise ValueError("download_incomplete")
            try:
                await asyncio.to_thread(self.check, temp, f)
            except ValueError:
                temp.unlink(missing_ok=True)
                raise
            temp.replace(file)


class Engine:
    def __init__(self, pool, catalog):
        self.pool, self.store = pool, catalog
        self.provider = Provider("llama", "", "unloaded")
        self.process = self.lease = self.secret = None
        self.devices = {}
        self.metrics = {}

    async def spawn(self, e):
        binary = Path(os.environ["COLAB_LLAMA_BIN"]).resolve(strict=True)
        if await asyncio.to_thread(digest, binary) != os.environ["COLAB_LLAMA_SHA256"]:
            raise ValueError("engine_checksum")
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        key = secrets.token_urlsafe(36)
        self.provider.base = f"http://127.0.0.1:{port}/v1"
        self.provider.headers = {"Authorization": "Bearer " + key}
        self.secret = self.store.root / secrets.token_hex(20)
        with os.fdopen(os.open(self.secret, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as f:
            f.write(key + "\n")
        env = {k: os.environ[k] for k in ("PATH", "HOME", "LD_LIBRARY_PATH") if k in os.environ}
        env["CUDA_VISIBLE_DEVICES"] = ",".join(self.pool.cards[i]["uuid"] for i in self.devices)
        args = [
            str(binary),
            "--host",
            "127.0.0.1",
            "--port",
            str(port),
            "--api-key-file",
            str(self.secret),
            "--model",
            str(self.store.path(e, 0)),
            "--alias",
            e["id"],
            "--ctx-size",
            str(e["context"]),
            "--parallel",
            "1",
            "--n-gpu-layers",
            "all",
            "--fit",
            "off",
            "--split-mode",
            "layer" if len(self.devices) > 1 else "none",
        ]
        if len(self.devices) > 1:
            args.extend(["--tensor-split", ",".join(map(str, self.devices.values()))])
        self.process = await asyncio.create_subprocess_exec(
            *args, env=env, stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL
        )

    async def usage(self):
        proc = await asyncio.create_subprocess_exec(
            "nvidia-smi",
            "--query-compute-apps=gpu_uuid,pid,used_gpu_memory",
            "--format=csv,noheader,nounits",
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
        )
        try:
            text, _ = await asyncio.wait_for(proc.communicate(), 5)
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()
        used = {}
        for row in text.decode().splitlines():
            uuid, pid, mib = row.split(", ")
            if int(pid) == self.process.pid:
                used[uuid] = int(mib)
        if (
            proc.returncode
            or self.lease not in self.pool.claims
            or any(used.get(self.pool.cards[i]["uuid"], 0) <= 0 for i in self.devices)
        ):
            raise ValueError("gpu_offload_unverified")
        return used

    def can_benchmark(self, allowed):
        return (self.provider.verified and self.lease in self.pool.claims
                and bool(self.devices) and set(self.devices).issubset(allowed or []))

    async def benchmark(self, client, allowed):
        # Fixed synthetic input only. The native endpoint reports actual tokenizer counts.
        if not self.can_benchmark(allowed):
            raise ValueError("engine_or_device_lost")
        started = time.monotonic()
        url = self.provider.base.removesuffix("/v1") + "/completion"
        payload = dict(
            prompt="Count from one to thirty in English.",
            n_predict=48,
            seed=41,
            temperature=0,
            cache_prompt=False,
            stream=False,
        )
        async with client.post(
            url, headers=self.provider.headers, json=payload, allow_redirects=False, timeout=90
        ) as r:
            if r.status != 200:
                raise ValueError("benchmark_failed")
            timings = (await r.json())["timings"]
        usage = await self.usage()
        if timings["predicted_n"] <= 0 or timings["predicted_per_second"] <= 0:
            raise ValueError("benchmark_failed")
        self.metrics.update(
            tokens=timings["predicted_n"],
            tokensPerSecond=timings["predicted_per_second"],
            benchmarkSeconds=round(time.monotonic() - started, 3),
            gpuMiB=usage,
        )
        status = Path(f"/proc/{self.process.pid}/status")
        if status.is_file():
            for line in status.read_text().splitlines():
                if line.startswith("VmHWM:"):
                    self.metrics["peakRamMiB"] = int(line.split()[1]) // 1024

    async def load(self, e, client, allowed=None):
        if self.lease:
            raise ValueError("already_loaded")
        await asyncio.to_thread(self.store.verify, e)
        self.devices = allocation(self.pool, e, allowed)
        self.lease = self.pool.acquire(list(self.devices), duration=float("inf"))
        self.provider.model = e["id"]
        self.provider.context = e["context"]
        start = time.monotonic()
        try:
            async with asyncio.timeout(240):
                await self.spawn(e)
                while True:
                    if self.process.returncode is not None or self.lease not in self.pool.claims:
                        raise ValueError("engine_or_device_lost")
                    try:
                        async with client.get(
                            self.provider.base + "/models",
                            headers=self.provider.headers,
                            allow_redirects=False,
                            timeout=4,
                        ) as res:
                            if res.status == 200 and any(
                                m["id"] == e["id"] for m in (await res.json())["data"]
                            ):
                                break
                    except (aiohttp.ClientConnectorError, TimeoutError):
                        pass
                    await asyncio.sleep(0.5)
                self.secret.unlink(missing_ok=True)
                loaded = time.monotonic()
                first = None
                async for part in stream_text(
                    self.provider, client, [dict(role="user", content="Respond with OK.")]
                ):
                    if part.strip() and first is None:
                        first = time.monotonic()
                if first is None:
                    raise ValueError("empty_probe")
                self.metrics = dict(
                    loadSeconds=round(loaded - start, 3),
                    firstTokenSeconds=round(first - loaded, 3),
                    gpuMiB=await self.usage(),
                    devices=list(self.devices),
                )
                self.provider.devices = list(self.devices)
                self.provider.verified = True
        except BaseException:
            await self.stop()
            raise

    async def stop(self):
        self.provider.verified = False
        self.provider.devices = []
        if self.process and self.process.returncode is None:
            try:
                self.process.terminate()
                await asyncio.wait_for(self.process.wait(), 8)
            except TimeoutError:
                self.process.kill()
                await self.process.wait()
            except ProcessLookupError:
                await self.process.wait()
        if self.secret:
            self.secret.unlink(missing_ok=True)
        if self.lease:
            self.pool.release(self.lease)
        self.process = self.lease = self.secret = None
        self.provider.headers = {}
        self.metrics = {}
        self.devices = {}

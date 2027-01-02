"""Private model manager supporting pinned GGUF, Hugging Face, ModelScope, and Ollama."""

import asyncio
import hashlib
import json
import os
import re
import shutil
from pathlib import Path, PurePosixPath
from urllib.parse import quote

import aiohttp
from aiohttp import web

from .gpu_compat import (
    estimate_gguf_required_mib,
    evaluate_compatibility,
    gpu_summary,
    live_cards_snapshot,
    pick_recommended_variant,
)
from .hub import Catalog, Engine, allocation
from .model_catalog import extended_catalog
from .model_engine_setup import prepare as prepare_llama_engine
from .model_library import approved_models, preview
from .ollama_runtime import OllamaRuntime, validate_ollama_tag

_REPO_RE = re.compile(r"^[\w-]+/[\w.-]+$")
_SHARD_RE = re.compile(r"^(.+)-(\d{5})-of-(\d{5})\.gguf$")
_QUANT_RE = re.compile(
    r"(IQ[1-4]_[A-Z]+|Q[2-8]_K_[LMS]|Q[2-8]_K|Q[2-8]_[01]|MXFP4|FP16|BF16|F16|F32)",
    re.IGNORECASE,
)
_UNCENSORED_HINTS = (
    "uncensored",
    "abliterated",
    "abliterate",
    "dolphin",
    "heretic",
    "lorablated",
    "obliterated",
)
_PRESET_TERMS = {
    "uncensored": "uncensored",
    "abliterated": "abliterated",
    "unsloth": "unsloth",
    "bartowski": "bartowski",
    "mradermacher": "mradermacher",
    "huihui": "huihui",
}
_DRIVE_ROOT = Path("/content/drive/MyDrive")
_DRIVE_MODELS_DIR = _DRIVE_ROOT / "ColabSuper" / "models"


def _default_model_dir() -> Path:
    explicit = os.environ.get("COLAB_MODEL_DIR", "").strip()
    if explicit:
        return Path(explicit)
    if os.environ.get("COLAB_USE_DRIVE") == "1" and _DRIVE_ROOT.is_dir():
        return _DRIVE_MODELS_DIR
    return Path.home() / ".colab-super" / "models"


def _is_uncensored(repo_id: str, tags: list | None = None) -> bool:
    haystack = repo_id.lower() + " " + " ".join(str(t).lower() for t in (tags or []))
    return any(hint in haystack for hint in _UNCENSORED_HINTS)


def _extract_quant(name: str) -> str:
    match = _QUANT_RE.search(name)
    return match.group(1).upper() if match else "GGUF"


def _extract_license(tags: list | None) -> str:
    for tag in tags or []:
        if isinstance(tag, str) and tag.startswith("license:") and len(tag) > 8:
            return tag[8:].strip()[:48] or "community"
    return "community"


def _hf_headers() -> dict | None:
    token = os.getenv("HF_TOKEN", "").strip()
    return {"Authorization": "Bearer " + token} if token else None


def configured(pool):
    path = os.getenv("COLAB_MODEL_MANIFEST")
    # Preserve an administrator's explicit catalog exactly. The built-in catalog
    # is used only when a pinned engine has been configured on this server.
    if not path and not (os.getenv("COLAB_LLAMA_BIN") and os.getenv("COLAB_LLAMA_SHA256")):
        return None
    root = _default_model_dir()
    entries = json.loads(Path(path).read_text()) if path else approved_models()
    return Engine(pool, Catalog(root, entries))


def _estimate_entry_params(total_bytes: int):
    gib = 1024**3
    if total_bytes <= 2 * gib:
        return 131072, 1024
    if total_bytes <= 6 * gib:
        return 262144, 1024
    if total_bytes <= 12 * gib:
        return 393216, 1536
    return 524288, 1536


def _safe_local_filename(remote_path: str) -> str:
    p = PurePosixPath(remote_path)
    if not p.parts or p.is_absolute() or ".." in p.parts or "\\" in remote_path:
        raise ValueError("invalid_file")
    name = p.name
    if not re.fullmatch(r"[\w-][\w.-]*\.gguf", name):
        stem = re.sub(r"[^A-Za-z0-9._-]+", "-", name).strip("-.")
        if not stem.endswith(".gguf"):
            stem += ".gguf"
        name = stem
    return name


def _build_variants(raw_files: list[dict], pool=None, allowed=None) -> list[dict]:
    """Group single/sharded .gguf files into downloadable variants with GPU compat."""
    groups: dict[str, dict] = {}
    singles: list[dict] = []
    for item in raw_files:
        path = item["path"]
        size = int(item.get("size") or 0)
        sha = str(item.get("sha256") or "")
        if size <= 4 or not path.endswith(".gguf"):
            continue
        base_name = PurePosixPath(path).name
        if base_name.lower().startswith("mmproj"):
            continue
        shard_match = _SHARD_RE.match(base_name)
        file_rec = {
            "name": _safe_local_filename(path),
            "remotePath": path,
            "size": size,
            "sha256": sha if re.fullmatch(r"[0-9a-f]{64}", sha) else "",
        }
        if shard_match:
            prefix, idx_s, total_s = shard_match.groups()
            key = f"{PurePosixPath(path).parent}/{prefix}:{total_s}"
            grp = groups.setdefault(key, {"expected": int(total_s), "parts": {}, "label": f"{prefix}-00001-of-{total_s}.gguf"})
            grp["parts"][int(idx_s)] = file_rec
        else:
            singles.append({"file": path, "files": [file_rec]})

    raw_variants = list(singles)
    for grp in groups.values():
        expected = grp["expected"]
        if len(grp["parts"]) == expected and all(i in grp["parts"] for i in range(1, expected + 1)):
            ordered = [grp["parts"][i] for i in range(1, expected + 1)]
            raw_variants.append({"file": ordered[0]["remotePath"], "files": ordered})

    variants = []
    for item in raw_variants:
        total_size = sum(f["size"] for f in item["files"])
        required_mib = estimate_gguf_required_mib(total_size)
        quant = _extract_quant(PurePosixPath(item["file"]).name)
        rec = {
            "file": item["file"],
            "name": PurePosixPath(item["file"]).name,
            "quant": quant,
            "size": total_size,
            "requiredMiB": required_mib,
            "files": item["files"],
            "recommended": False,
        }
        if pool is not None:
            compat = evaluate_compatibility(pool, required_mib, allowed)
            rec.update(compat)
        else:
            from .gpu_compat import classify_gpu_tier

            rec["compatibility"] = "unknown"
            rec["gpuTier"] = classify_gpu_tier(required_mib)
            rec["devices"] = []
        variants.append(rec)

    recommended = pick_recommended_variant(variants)
    if recommended:
        for v in variants:
            v["recommended"] = v["file"] == recommended
    variants.sort(key=lambda v: (not v["recommended"], v["size"]))
    return variants


def _disk_free_bytes(path: Path) -> int:
    probe = path
    while not probe.exists() and probe.parent != probe:
        probe = probe.parent
    try:
        return int(shutil.disk_usage(probe).free)
    except OSError:
        return 0


class Manager:
    def __init__(self, engine, jobs):
        self.engine = engine
        self.jobs = jobs
        self.pool = engine.pool if engine else jobs.pool
        self.storage_dir = engine.store.root if engine else _default_model_dir()
        self.using_drive = str(self.storage_dir).startswith(str(_DRIVE_ROOT))
        self.ollama = OllamaRuntime(self.pool, self.storage_dir / "ollama")
        self.ollama_snapshot = self.ollama.snapshot()
        self.task = None
        self.action = self.item = self.error = None
        self.stage = self.stage_ar = self.runtime_kind = None

    def notify(self):
        if self.engine is not None:
            self.engine.pool.publish("llama", self.jobs.describe(self.engine.provider))

    async def refresh_ollama(self, client, *, force: bool = False):
        try:
            self.ollama_snapshot = await self.ollama.refresh(client, force=force)
        except Exception:
            self.ollama_snapshot = self.ollama.snapshot()

    def _build_progress(self) -> dict:
        if not self.action:
            return {
                "active": False,
                "action": None,
                "stage": None,
                "stageAr": None,
                "item": None,
                "runtime": None,
                "received": 0,
                "size": 0,
                "percent": 0,
                "speed": 0,
                "etaSeconds": None,
            }
        if self.runtime_kind == "ollama" and self.ollama.progress:
            p = self.ollama.progress
            return {
                "active": True,
                "action": self.action,
                "stage": p.get("stage") or self.stage,
                "stageAr": p.get("stageAr") or self.stage_ar,
                "item": self.item,
                "runtime": "ollama",
                "received": int(p.get("received") or 0),
                "size": int(p.get("size") or 0),
                "percent": int(p.get("percent") or 0),
                "speed": int(p.get("speed") or 0),
                "etaSeconds": p.get("etaSeconds"),
            }
        if self.engine and self.item in self.engine.store.entries:
            e = self.engine.store.entries[self.item]
            st = self.engine.store.status(e)
            size = int(st["size"] or 0)
            received = int(st["received"] or 0)
            pct = min(100, int(received * 100 / size)) if size > 0 else 0
            stage = self.stage or st.get("stage") or self.action
            stage_map = {
                "downloading": "جارٍ التنزيل على قرص السيرفر",
                "verifying": "جارٍ التحقق من سلامة الملفات والبصمة",
                "loading": "جارٍ تحميل النموذج على كرت الشاشة (VRAM)",
                "start": "جارٍ تحميل النموذج على كرت الشاشة (VRAM)",
                "benchmark": "جارٍ قياس الأداء على كرت الشاشة",
            }
            return {
                "active": True,
                "action": self.action,
                "stage": stage,
                "stageAr": self.stage_ar or stage_map.get(stage, "جارٍ التنفيذ على السيرفر"),
                "item": self.item,
                "runtime": "llama",
                "received": received,
                "size": size,
                "percent": pct,
                "speed": int(st.get("speed") or 0),
                "etaSeconds": st.get("etaSeconds"),
            }
        return {
            "active": True,
            "action": self.action,
            "stage": self.stage or self.action,
            "stageAr": self.stage_ar or "جارٍ التنفيذ على السيرفر",
            "item": self.item,
            "runtime": self.runtime_kind or "server",
            "received": 0,
            "size": 0,
            "percent": 0,
            "speed": 0,
            "etaSeconds": None,
        }

    def _enriched_catalog(self, allowed=None) -> list[dict]:
        installed_names = {m["name"] for m in self.ollama_snapshot.get("models") or []}
        active_name = self.ollama_snapshot.get("active")
        out = []
        for entry in extended_catalog():
            compat = evaluate_compatibility(self.pool, entry["requiredMiB"], allowed)
            tag = entry["repoOrTag"]
            is_installed = tag in installed_names or (":" not in tag and f"{tag}:latest" in installed_names)
            is_active = bool(active_name and (active_name == tag or active_name == f"{tag}:latest"))
            out.append(
                {
                    **entry,
                    **compat,
                    "installed": is_installed,
                    "active": is_active,
                }
            )
        return out

    def _common_status(self, allowed=None) -> dict:
        return {
            "gpus": live_cards_snapshot(self.pool, allowed),
            "gpuSummary": gpu_summary(self.pool, allowed),
            "catalog": self._enriched_catalog(allowed),
            "ollama": self.ollama_snapshot,
            "progress": self._build_progress(),
            "storage": {
                "activeDir": str(self.storage_dir),
                "diskFreeBytes": _disk_free_bytes(self.storage_dir),
                "driveMounted": _DRIVE_ROOT.is_dir(),
                "driveDir": str(_DRIVE_MODELS_DIR),
                "usingDrive": self.using_drive,
            },
            "hfTokenConfigured": bool(os.getenv("HF_TOKEN", "").strip()),
            "providers": sorted(self.jobs.providers.keys()),
        }

    def status(self, allowed=None):
        engine = self.engine
        if engine is None:
            return dict(
                configured=False,
                models=[],
                library=preview(),
                engineState="setup_required",
                action=self.action,
                item=self.item,
                error=self.error,
                active=None,
                metrics={},
                **self._common_status(allowed),
            )
        models = []
        for e in engine.store.entries.values():
            req_mib = int(
                (sum(f["size"] for f in e["files"]) + e["context"] * e["kvBytesPerToken"]) / 2**20
                + e["overheadMiB"]
            )
            compat = evaluate_compatibility(engine.pool, req_mib, allowed)
            try:
                devices = list(allocation(engine.pool, e, allowed))
            except ValueError:
                devices = []
            st = engine.store.status(e)
            models.append(
                dict(
                    **{k: e[k] for k in ("id", "repo", "license", "revision", "context")},
                    quant=e.get("quant", ""),
                    language=e.get("language", ""),
                    name=e.get("name", e["id"]),
                    category=e.get("category", "custom"),
                    parametersB=e.get("parametersB"),
                    baseRepo=e.get("baseRepo", e["repo"]),
                    quantizedBy=e.get("quantizedBy", e["repo"].split("/")[0]),
                    source=e.get("source", "huggingface"),
                    runtime="llama",
                    uncensored=bool(e.get("uncensored", _is_uncensored(e["repo"]))),
                    dynamic=bool(e.get("dynamic", False)),
                    **st,
                    **{k: v for k, v in compat.items() if k != "devices"},
                    devices=devices,
                )
            )
        return dict(
            configured=True,
            models=models,
            library=preview(),
            engineState="configured",
            action=self.action,
            item=self.item,
            error=self.error,
            active=engine.provider.model if engine.provider.verified else None,
            metrics=engine.metrics,
            **self._common_status(allowed),
        )

    async def execute(self, action, entry, client, allowed):
        engine = self.engine
        try:
            if action in ("download", "hf_download"):
                self.stage, self.stage_ar = "downloading", "جارٍ التنزيل على قرص السيرفر"
                await engine.store.download(entry, client)
            elif action in ("install_start", "hf_install_start"):
                # A single approved job survives client UI closure. The store
                # verifies the complete file before the engine can load;
                # Engine.load independently checks device allocation again.
                self.stage, self.stage_ar = "downloading", "جارٍ التنزيل على قرص السيرفر"
                await engine.store.download(entry, client)
                self.stage, self.stage_ar = "loading", "جارٍ تحميل النموذج على كرت الشاشة (VRAM)"
                async with self.jobs.locks["llama"]:
                    await engine.load(entry, client, allowed)
            elif action == "delete":
                engine.store.delete(entry)
            elif action == "start":
                self.stage, self.stage_ar = "loading", "جارٍ تحميل النموذج على كرت الشاشة (VRAM)"
                async with self.jobs.locks["llama"]:
                    await engine.load(entry, client, allowed)
            elif action == "benchmark":
                self.stage, self.stage_ar = "benchmark", "جارٍ قياس الأداء على كرت الشاشة"
                async with self.jobs.locks["llama"]:
                    await engine.benchmark(client, allowed)
            elif action == "stop":
                self.stage, self.stage_ar = "stopping", "جارٍ إيقاف النموذج وتحرير الـ VRAM"
                async with self.jobs.locks["llama"]:
                    await engine.stop()
        except asyncio.CancelledError:
            self.error = "operation_cancelled"
            raise
        except (ValueError, OSError, RuntimeError, KeyError) as exc:
            self.error = _classify_error(exc)
        except Exception:
            self.error = "operation_failed"
        finally:
            engine.store.speed.clear()
            engine.store.stage.clear()
            engine.store.eta.clear()
            self.notify()

    async def execute_setup_engine(self, which: str, client):
        try:
            if which == "llama":
                self.stage, self.stage_ar = "setup_llama", "جارٍ تنزيل وتجهيز محرك llama.cpp (CUDA)"
                params = await asyncio.to_thread(
                    prepare_llama_engine,
                    self.storage_dir.parent / "model-engine",
                    mode="cuda",
                )
                os.environ.update(params)
                engine = Engine(self.pool, Catalog(self.storage_dir, approved_models()))
                self.engine = engine
                self.jobs.providers["llama"] = engine.provider
                self.jobs.locks.setdefault("llama", asyncio.Lock())
                self.notify()
            elif which == "ollama":
                def _on_stage(stage, stage_ar):
                    self.stage, self.stage_ar = stage, stage_ar

                self.stage, self.stage_ar = "setup_ollama", "جارٍ تجهيز وتشغيل محرك Ollama على السيرفر"
                self.ollama_snapshot = await self.ollama.setup(client, on_stage=_on_stage)
        except asyncio.CancelledError:
            self.error = "operation_cancelled"
            raise
        except (ValueError, OSError, RuntimeError, KeyError) as exc:
            self.error = _classify_error(exc)
        except Exception:
            self.error = "operation_failed"

    async def execute_ollama(self, action: str, tag: str, client):
        try:
            if action in ("ollama_pull", "ollama_install_start"):
                if not (await self.ollama.refresh(client, force=True))["running"]:
                    raise ValueError("ollama_not_running")
                self.stage, self.stage_ar = "downloading", "جارٍ سحب النموذج من Ollama إلى السيرفر"
                await self.ollama.pull(tag, client)
                if action == "ollama_install_start":
                    self.stage, self.stage_ar = "loading", "جارٍ تحميل النموذج على كرت الشاشة (VRAM)"
                    await self.ollama.start(tag, client, self.jobs)
            elif action == "ollama_start":
                self.stage, self.stage_ar = "loading", "جارٍ تحميل النموذج على كرت الشاشة (VRAM)"
                await self.ollama.start(tag, client, self.jobs)
            elif action == "ollama_stop":
                self.stage, self.stage_ar = "stopping", "جارٍ تفريغ نموذج Ollama من كرت الشاشة"
                await self.ollama.unload(client, self.jobs)
            elif action == "ollama_delete":
                self.stage, self.stage_ar = "deleting", "جارٍ حذف نموذج Ollama من قرص السيرفر"
                await self.ollama.delete(tag, client, self.jobs)
            self.ollama_snapshot = self.ollama.snapshot()
        except asyncio.CancelledError:
            self.error = "operation_cancelled"
            raise
        except (ValueError, OSError, RuntimeError, KeyError) as exc:
            self.error = _classify_error(exc)
        except Exception:
            self.error = "operation_failed"

    def clear(self, task):
        if task is self.task:
            self.task = self.action = self.item = None
            self.stage = self.stage_ar = self.runtime_kind = None

    def selected(self, data):
        ids = data.get("devices")
        if ids is not None and (
            not isinstance(ids, list)
            or len(ids) > 64
            or any(type(i) is not int or i < 0 for i in ids)
            or len(ids) != len(set(ids))
        ):
            raise web.HTTPBadRequest()
        return ids

    async def request(self, data, client):
        if data.get("epoch") != self.pool.epoch:
            raise web.HTTPConflict()
        action = data.get("action")
        if action == "cancel":
            target = data.get("id") or data.get("tag")
            cancellable = (
                "download",
                "install_start",
                "start",
                "hf_download",
                "hf_install_start",
                "setup_engine",
                "ollama_pull",
                "ollama_install_start",
                "ollama_start",
            )
            if self.task and self.action in cancellable and (target is None or self.item == target):
                self.task.cancel()
                await asyncio.gather(self.task, return_exceptions=True)
            return

        if action == "unload_all":
            if self.task:
                raise web.HTTPConflict()
            if self.engine and (self.engine.provider.verified or self.engine.lease):
                if self.jobs.locks["llama"].locked():
                    raise web.HTTPConflict()
                async with self.jobs.locks["llama"]:
                    await self.engine.stop()
                self.notify()
            await self.ollama.unload(client, self.jobs)
            self.ollama_snapshot = self.ollama.snapshot()
            return

        if action == "set_storage":
            if self.task:
                raise web.HTTPConflict()
            if self.engine and (self.engine.provider.verified or self.engine.lease):
                raise web.HTTPConflict()
            if self.ollama.active_model:
                raise web.HTTPConflict()
            use_drive = data.get("useDrive")
            if type(use_drive) is not bool:
                raise web.HTTPBadRequest()
            if use_drive:
                if not _DRIVE_ROOT.is_dir():
                    raise web.HTTPConflict(text="drive_not_mounted")
                target_dir = _DRIVE_MODELS_DIR
            else:
                target_dir = Path(os.environ.get("COLAB_MODEL_DIR", Path.home() / ".colab-super" / "models"))
            target_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
            self.storage_dir = target_dir
            self.using_drive = use_drive
            if self.engine is not None:
                self.engine.store.root = target_dir
            self.ollama.models_dir = target_dir / "ollama"
            return

        if action == "setup_engine":
            if self.task:
                raise web.HTTPConflict()
            which = data.get("engine")
            if which not in ("llama", "ollama"):
                raise web.HTTPBadRequest()
            self.action, self.item, self.error = action, which, None
            self.runtime_kind = which
            self.stage, self.stage_ar = f"setup_{which}", "جارٍ تجهيز المحرك على السيرفر"
            self.task = asyncio.create_task(self.execute_setup_engine(which, client))
            self.task.add_done_callback(self.clear)
            return

        if action in ("ollama_pull", "ollama_install_start", "ollama_start", "ollama_stop", "ollama_delete"):
            if self.task:
                raise web.HTTPConflict()
            tag = ""
            if action != "ollama_stop":
                try:
                    tag = validate_ollama_tag(data.get("tag") or data.get("id") or "")
                except ValueError:
                    raise web.HTTPBadRequest()
            if action in ("ollama_pull", "ollama_install_start", "ollama_start"):
                snap = await self.ollama.refresh(client, force=True)
                if not snap["running"]:
                    raise web.HTTPConflict(text="ollama_not_running")
            self.action, self.item, self.error = action, tag or "ollama", None
            self.runtime_kind = "ollama"
            self.stage, self.stage_ar = action, "جارٍ تنفيذ أمر Ollama على السيرفر"
            self.task = asyncio.create_task(self.execute_ollama(action, tag, client))
            self.task.add_done_callback(self.clear)
            return

        if action in ("hf_download", "hf_install_start"):
            if not self.engine:
                raise web.HTTPConflict(text="llama_engine_not_configured")
            if self.task or self.jobs.locks["llama"].locked():
                raise web.HTTPConflict()
            repo = data.get("repo", "")
            source = data.get("source", "huggingface")
            if source not in ("huggingface", "modelscope"):
                raise web.HTTPBadRequest()
            if not isinstance(repo, str) or not _REPO_RE.fullmatch(repo.strip()) or ".." in repo:
                raise web.HTTPBadRequest()
            repo = repo.strip()
            allowed = self.selected(data)
            info = await inspect_public_repo(client, repo, source=source, pool=self.pool, allowed=allowed)
            wanted = data.get("file")
            variants = info["variants"]
            if wanted:
                variant = next((v for v in variants if v["file"] == wanted or v["name"] == wanted), None)
            else:
                variant = next((v for v in variants if v["recommended"]), variants[0] if variants else None)
            if variant is None:
                raise web.HTTPBadRequest()
            kv, overhead = _estimate_entry_params(variant["size"])
            short_hash = hashlib.sha256(f"{source}:{repo}:{info['revision']}:{variant['file']}".encode()).hexdigest()[:8]
            slug = re.sub(r"[^A-Za-z0-9_-]+", "-", PurePosixPath(variant["file"]).stem).strip("-")[:40] or "model"
            entry_id = f"{slug}-{short_hash}"
            entry = {
                "id": entry_id,
                "name": f"{repo.split('/')[-1]} ({variant['quant']})",
                "repo": repo,
                "revision": info["revision"],
                "license": info["license"],
                "category": "chat",
                "language": "multilingual",
                "quant": variant["quant"],
                "source": source,
                "uncensored": info["uncensored"],
                "context": 4096,
                "kvBytesPerToken": kv,
                "overheadMiB": overhead,
                "files": variant["files"],
                "dynamic": True,
            }
            active = self.engine.provider.model if self.engine.provider.verified else None
            if active and action == "hf_install_start":
                raise web.HTTPConflict()
            try:
                allocation(self.engine.pool, entry, allowed)
            except ValueError:
                raise web.HTTPConflict()
            registered = self.engine.store.register(entry)
            self.action, self.item, self.error = action, registered["id"], None
            self.runtime_kind = "llama"
            self.stage, self.stage_ar = "downloading", "جارٍ التنزيل على قرص السيرفر"
            self.task = asyncio.create_task(self.execute(action, registered, client, allowed))
            self.task.add_done_callback(self.clear)
            return

        if not self.engine:
            raise web.HTTPConflict()
        store = self.engine.store
        name = data.get("id")
        if (
            not isinstance(name, str)
            or name not in store.entries
            or action not in ("download", "install_start", "start", "stop", "delete", "benchmark")
        ):
            raise web.HTTPBadRequest()
        if self.task or self.jobs.locks["llama"].locked():
            raise web.HTTPConflict()
        active = self.engine.provider.model if self.engine.provider.verified else None
        if action in ("benchmark", "stop"):
            if active != name:
                raise web.HTTPConflict()
        elif active == name or (active and action in ("start", "install_start")):
            raise web.HTTPConflict()
        allowed = self.selected(data)
        if action == "benchmark" and not self.engine.can_benchmark(allowed):
            raise web.HTTPConflict()
        if action in ("start", "download", "install_start"):
            try:
                allocation(self.engine.pool, store.entries[name], allowed)
            except ValueError:
                raise web.HTTPConflict()
        self.action, self.item, self.error = action, name, None
        self.runtime_kind = "llama"
        self.task = asyncio.create_task(self.execute(action, store.entries[name], client, allowed))
        self.task.add_done_callback(self.clear)

    async def monitor(self):
        engine = self.engine
        if engine and engine.provider.verified and engine.lease in engine.pool.claims:
            peak = engine.metrics.setdefault("sampledPeakUsedMiB", {})
            for i in engine.devices:
                card = engine.pool.cards[i]
                peak[i] = max(peak.get(i, 0), card["totalMiB"] - card["freeMiB"])
        if (
            engine
            and engine.lease
            and (
                (not engine.provider.verified and self.action not in ("start", "install_start", "hf_install_start", "stop"))
                or engine.lease not in engine.pool.claims
                or (engine.process and engine.process.returncode is not None)
            )
        ):
            if self.action in ("start", "install_start", "hf_install_start") and self.task:
                self.task.cancel()
                await asyncio.gather(self.task, return_exceptions=True)
            await engine.stop()
            self.error = "engine_or_device_lost"
            self.notify()

    async def close(self):
        if self.task:
            self.task.cancel()
            await asyncio.gather(self.task, return_exceptions=True)
        if self.engine:
            await self.engine.stop()
        await self.ollama.close()


_KNOWN_ERRORS = {
    "insufficient_vram",
    "insufficient_disk",
    "checksum_mismatch",
    "engine_checksum",
    "engine_or_device_lost",
    "gpu_offload_unverified",
    "download_failed",
    "unsafe_model_redirect",
    "download_incomplete",
    "unexpected_size",
    "benchmark_failed",
    "empty_probe",
    "already_loaded",
    "ollama_not_running",
    "ollama_pull_failed",
    "ollama_start_failed",
    "ollama_delete_failed",
    "ollama_download_failed",
    "unsupported_ollama_platform",
    "unsupported_engine_platform",
    "cuda_driver_unsupported",
    "insufficient_engine_disk",
    "engine_version_mismatch",
    "llama_engine_not_configured",
    "drive_not_mounted",
    "invalid_hf_repo",
    "invalid_ollama_tag",
    "variant_not_found",
    "repo_inspect_failed",
}


def _classify_error(exc: Exception) -> str:
    code = str(exc)
    return code if code in _KNOWN_ERRORS else "check_engine_and_files"


async def search_public(client, query, *, source="huggingface", preset=None):
    """Search Hugging Face or ModelScope GGUF repositories."""
    if not isinstance(query, str):
        raise web.HTTPBadRequest()
    cleaned = query.strip()
    if preset in _PRESET_TERMS:
        term = _PRESET_TERMS[preset]
        if term.lower() not in cleaned.lower():
            cleaned = f"{cleaned} {term}".strip()
    if not 1 <= len(cleaned) <= 100:
        raise web.HTTPBadRequest()
    if source == "modelscope":
        return await _search_modelscope(client, cleaned)
    params = dict(search=cleaned, filter="gguf", limit=20, full="true")
    kwargs = {"params": params, "allow_redirects": False, "timeout": 12}
    headers = _hf_headers()
    if headers:
        kwargs["headers"] = headers
    try:
        async with client.get("https://huggingface.co/api/models", **kwargs) as response:
            if response.status != 200:
                raise web.HTTPBadGateway()
            rows = await response.json()
        result = []
        for row in rows:
            files = [
                f["rfilename"] for f in row.get("siblings", []) if f.get("rfilename", "").endswith(".gguf")
            ]
            if files:
                if not isinstance(row.get("id"), str) or not row["id"].strip():
                    raise web.HTTPBadGateway()
                tags = row.get("tags", [])[:40]
                result.append(
                    dict(
                        id=row["id"],
                        revision=row.get("sha"),
                        task=row.get("pipeline_tag"),
                        tags=tags,
                        files=files[:30],
                        source="huggingface",
                        uncensored=_is_uncensored(row["id"], tags),
                    )
                )
        return result
    except (TimeoutError, OSError, ValueError, TypeError, KeyError, AttributeError):
        raise web.HTTPBadGateway()


async def _search_modelscope(client, query: str):
    params = {"PageSize": 20, "PageNumber": 1, "Search": query}
    try:
        async with client.get(
            "https://modelscope.cn/api/v1/models",
            params=params,
            allow_redirects=False,
            timeout=12,
        ) as response:
            if response.status != 200:
                raise web.HTTPBadGateway()
            payload = await response.json()
        models = ((payload.get("Data") or {}).get("Models") or []) if isinstance(payload, dict) else []
        result = []
        for row in models:
            if not isinstance(row, dict):
                continue
            path = str(row.get("Path") or "").strip()
            name = str(row.get("Name") or "").strip()
            repo_id = f"{path}/{name}" if path and name else ""
            if not repo_id or not _REPO_RE.fullmatch(repo_id):
                continue
            if "gguf" not in repo_id.lower() and "gguf" not in str(row.get("Description") or "").lower():
                continue
            tags = [str(t) for t in (row.get("Tags") or [])][:40]
            result.append(
                dict(
                    id=repo_id,
                    revision="master",
                    task=str(row.get("Tasks") or "text-generation"),
                    tags=tags,
                    files=[],
                    source="modelscope",
                    uncensored=_is_uncensored(repo_id, tags),
                )
            )
        return result
    except (TimeoutError, OSError, ValueError, TypeError, KeyError, AttributeError):
        raise web.HTTPBadGateway()


async def inspect_public_repo(client, repo, *, source="huggingface", pool=None, allowed=None) -> dict:
    """Resolve authoritative revision, GGUF sizes, LFS SHA256s, and GPU compat."""
    if not isinstance(repo, str) or not _REPO_RE.fullmatch(repo.strip()) or ".." in repo:
        raise web.HTTPBadRequest()
    repo = repo.strip()
    if source == "modelscope":
        return await _inspect_modelscope_repo(client, repo, pool=pool, allowed=allowed)
    if source != "huggingface":
        raise web.HTTPBadRequest()
    headers = _hf_headers()
    meta_kwargs = {"allow_redirects": False, "timeout": 12}
    if headers:
        meta_kwargs["headers"] = headers
    try:
        meta_url = f"https://huggingface.co/api/models/{quote(repo, safe='/')}"
        async with client.get(meta_url, **meta_kwargs) as meta_resp:
            if meta_resp.status != 200:
                raise web.HTTPBadGateway()
            meta = await meta_resp.json()
        sha = str(meta.get("sha") or "")
        if not re.fullmatch(r"[0-9a-f]{40}", sha):
            raise web.HTTPBadGateway()
        tags = meta.get("tags") or []
        tree_url = f"https://huggingface.co/api/models/{quote(repo, safe='/')}/tree/{sha}?recursive=true"
        async with client.get(tree_url, **meta_kwargs) as tree_resp:
            if tree_resp.status != 200:
                raise web.HTTPBadGateway()
            tree = await tree_resp.json()
        raw_files = []
        for entry in tree:
            if not isinstance(entry, dict) or entry.get("type") != "file":
                continue
            path = str(entry.get("path") or "")
            if not path.endswith(".gguf"):
                continue
            lfs = entry.get("lfs") if isinstance(entry.get("lfs"), dict) else {}
            size = int(lfs.get("size") or entry.get("size") or 0)
            oid = str(lfs.get("oid") or "")
            raw_files.append({"path": path, "size": size, "sha256": oid})
        variants = _build_variants(raw_files, pool=pool, allowed=allowed)
        return {
            "id": repo,
            "source": "huggingface",
            "revision": sha,
            "task": meta.get("pipeline_tag"),
            "license": _extract_license(tags),
            "tags": tags[:40],
            "uncensored": _is_uncensored(repo, tags),
            "variants": variants,
        }
    except web.HTTPException:
        raise
    except (TimeoutError, OSError, ValueError, TypeError, KeyError, AttributeError, aiohttp.ClientError):
        raise web.HTTPBadGateway()


async def _inspect_modelscope_repo(client, repo: str, *, pool=None, allowed=None) -> dict:
    try:
        url = f"https://modelscope.cn/api/v1/models/{quote(repo, safe='/')}/repo/files?Recursive=True"
        async with client.get(url, allow_redirects=False, timeout=12) as resp:
            if resp.status != 200:
                raise web.HTTPBadGateway()
            payload = await resp.json()
        files = ((payload.get("Data") or {}).get("Files") or []) if isinstance(payload, dict) else []
        raw_files = []
        revision = "master"
        for f in files:
            if not isinstance(f, dict) or f.get("Type") != "blob":
                continue
            path = str(f.get("Path") or f.get("Name") or "")
            if not path.endswith(".gguf"):
                continue
            rev = str(f.get("Revision") or "")
            if rev and re.fullmatch(r"[A-Za-z0-9._-]{1,64}", rev):
                revision = rev
            sha = str(f.get("Sha256") or "")
            raw_files.append({"path": path, "size": int(f.get("Size") or 0), "sha256": sha})
        variants = _build_variants(raw_files, pool=pool, allowed=allowed)
        return {
            "id": repo,
            "source": "modelscope",
            "revision": revision,
            "task": "text-generation",
            "license": "community",
            "tags": [],
            "uncensored": _is_uncensored(repo, []),
            "variants": variants,
        }
    except web.HTTPException:
        raise
    except (TimeoutError, OSError, ValueError, TypeError, KeyError, AttributeError, aiohttp.ClientError):
        raise web.HTTPBadGateway()

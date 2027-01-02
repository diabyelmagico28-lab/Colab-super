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
from .hub import Catalog, Engine, allocation, validate_entry
from .model_catalog import extended_catalog
from .model_engine_setup import prepare as prepare_llama_engine
from .model_library import approved_models, preview
from .ollama_runtime import OllamaRuntime, validate_ollama_tag
from .model_preflight import plan, verify_gguf_source, ollama_manifest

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
        if size <= 4 or not path.endswith(".gguf") or not re.fullmatch(r"[0-9a-f]{64}", sha):
            continue
        base_name = PurePosixPath(path).name
        if base_name.lower().startswith("mmproj"):
            continue
        shard_match = _SHARD_RE.match(base_name)
        try:
            name = _safe_local_filename(path)
        except ValueError:
            continue
        if ".." in name:
            continue
        file_rec = {
            "name": name,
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


def _same_ollama_tag(left, right):
    if not left or not right:
        return False
    return left == right or left + ":latest" == right or right + ":latest" == left


def _installed_ollama(snapshot, tag):
    if not snapshot.get("running"):
        return None
    found = next((model for model in snapshot.get("models") or []
                  if _same_ollama_tag(model["name"], tag)), None)
    if found:
        return dict(found, digest=str(found.get("digest", "")).removeprefix("sha256:"))
    return None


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
        self.request_lock = asyncio.Lock()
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
        if self.ollama.managed_activation and not self.ollama_snapshot.get("active"):
            provider = self.jobs.providers.get("ollama")
            if provider is not None:
                provider.verified = False
                provider.devices = []
                self.pool.publish("ollama", self.jobs.describe(provider))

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
                    "sourceVerified": False,
                }
            )
        existing_names = {r["repoOrTag"] for r in out}
        for model in self.ollama_snapshot.get("models") or []:
            tag = model["name"]
            if tag in existing_names or (tag.endswith(":latest") and tag[:-7] in existing_names):
                continue
            size = int(model.get("size") or 0)
            if size <= 0:
                continue
            compat = evaluate_compatibility(self.pool, estimate_gguf_required_mib(size), allowed)
            out.append(dict(id="installed-ollama-" + hashlib.sha256(tag.encode()).hexdigest()[:12],
                            name=tag, source="ollama", runtime="ollama", repoOrTag=tag,
                            category="custom", quant="غير محدد", sizeBytes=size,
                            installed=True, active=_same_ollama_tag(active_name, tag), **compat))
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

    async def execute_ollama(self, action: str, tag: str, client, expected_digest=None, allowed=None, expected_size=None):
        try:
            if action in ("ollama_pull", "ollama_install_start"):
                if not (await self.ollama.refresh(client, force=True))["running"]:
                    raise ValueError("ollama_not_running")
                self.stage, self.stage_ar = "downloading", "جارٍ سحب النموذج من Ollama إلى السيرفر"
                await self.ollama.pull(tag, client, expected_size=expected_size)
                installed = _installed_ollama(self.ollama.snapshot(), tag)
                if not installed or installed.get("digest") != expected_digest:
                    raise ValueError("model_manifest_changed")
                if action == "ollama_install_start":
                    self.stage, self.stage_ar = "loading", "جارٍ تحميل النموذج على كرت الشاشة (VRAM)"
                    fresh = await self.check_ollama(tag, client, allowed, installed_only=True)
                    if (not fresh.get("verified") or fresh.get("digest") != expected_digest):
                        raise ValueError("model_manifest_changed")
                    if not fresh.get("resourcesFit") or not fresh.get("startReady"):
                        raise ValueError("insufficient_vram")
                    async with self.jobs.locks.setdefault("ollama", asyncio.Lock()):
                        await self.ollama.start(tag, client, self.jobs, allowed=allowed)
            elif action == "ollama_start":
                self.stage, self.stage_ar = "loading", "جارٍ تحميل النموذج على كرت الشاشة (VRAM)"
                async with self.jobs.locks.setdefault("ollama", asyncio.Lock()):
                    await self.ollama.start(tag, client, self.jobs, allowed=allowed)
            elif action == "ollama_stop":
                self.stage, self.stage_ar = "stopping", "جارٍ تفريغ نموذج Ollama من كرت الشاشة"
                async with self.jobs.locks.setdefault("ollama", asyncio.Lock()):
                    await self.ollama.unload(client, self.jobs)
            elif action == "ollama_delete":
                self.stage, self.stage_ar = "deleting", "جارٍ حذف نموذج Ollama من قرص السيرفر"
                async with self.jobs.locks.setdefault("ollama", asyncio.Lock()):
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

    async def public_entry(self, data, client):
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
        variant = next((v for v in variants if v["file"] == wanted), None)
        if variant is None:
            raise web.HTTPBadRequest(text="variant_not_found")
        if data.get("revision") is not None and data["revision"] != info["revision"]:
            raise web.HTTPConflict(text="model_manifest_changed")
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
        validate_entry(entry)
        return entry, allowed

    async def check_entry(self, entry, client, allowed):
        store = self.engine.store if self.engine else None
        familiar = store and entry["id"] in store.entries
        state = store.status(entry) if familiar else {"present": False, "received": 0}
        required = estimate_gguf_required_mib(
            sum(f["size"] for f in entry["files"]), entry["context"], entry["kvBytesPerToken"], entry["overheadMiB"]
        )
        size = sum(f["size"] for f in entry["files"])
        result = plan(self.pool, allowed, size, _disk_free_bytes(self.storage_dir),
                      state["received"], required, installed=state["present"])
        try:
            if any(not re.fullmatch(r"[0-9a-f]{64}", f.get("sha256", "")) for f in entry["files"]):
                raise ValueError("unverified_model_files")
            # A local size match plus pinned source hash is metadata only.
            # Engine.load and Catalog.download verify full SHA256 inside the
            # tracked background operation; don't re-hash huge models on every
            # metadata request, especially after client timeout.
            if not state["present"]:
                await verify_gguf_source(client, entry)
            result.update(verified=True, engineReady=self.engine is not None,
                          verificationKind="local_size_manifest" if state["present"] else "remote_range_metadata",
                          revision=entry["revision"], source=entry.get("source", "huggingface"),
                          license=entry["license"],
                          startReady=bool(self.engine and not self.engine.provider.verified))
        except (ValueError, OSError) as exc:
            result.update(verified=False, error=_classify_error(exc))
        return result

    async def check_ollama(self, tag, client, allowed, *, installed_only=False):
        tag = validate_ollama_tag(tag)
        await self.refresh_ollama(client, force=True)
        installed = _installed_ollama(self.ollama_snapshot, tag)
        if installed_only and not installed:
            return {"verified": False, "error": "model_not_installed", "resourcesFit": False}
        try:
            # An installed local model may be used offline after actual daemon
            # metadata confirms it; for pulling, always inspect the live registry.
            if installed_only:
                digest = installed.get("digest", "")
                size = int(installed.get("size") or 0)
                if size <= 0 or not re.fullmatch(r"[0-9a-f]{64}", digest):
                    raise ValueError("unverified_model_files")
                manifest = dict(size=size, digest=digest)
            else:
                manifest = await ollama_manifest(client, tag)
            size = manifest["size"]
            if installed and not installed_only and installed.get("digest") != manifest["digest"]:
                raise ValueError("model_manifest_changed")
            hint = next((r["requiredMiB"] for r in extended_catalog() if _same_ollama_tag(r["repoOrTag"], tag)), 0)
            configured_dir = os.environ.get("OLLAMA_MODELS", "").strip()
            actual_dir = self.ollama.daemon_models_dir or (Path(configured_dir) if configured_dir else None)
            disk = _disk_free_bytes(actual_dir) if actual_dir else 0
            result = plan(self.pool, allowed, size, disk,
                          required=max(hint, estimate_gguf_required_mib(size)),
                          installed=bool(installed and installed.get("digest") == manifest["digest"]))
            cards = set(self.pool.cards)
            can_start = bool(cards and not self.pool.occupied() and
                             (allowed is None or cards <= set(allowed)) and
                             self.ollama_snapshot.get("stateKnown") and
                             not self.ollama_snapshot.get("runningModels"))
            return dict(result, verified=True, digest=manifest["digest"], source="ollama",
                        engineReady=bool(self.ollama_snapshot.get("running")), startReady=can_start,
                        storageKnown=bool(actual_dir), storageLocation=str(actual_dir) if actual_dir else None)
        except (ValueError, OSError) as exc:
            return {"verified": False, "error": _classify_error(exc), "resourcesFit": False}

    async def preflight(self, data, client):
        allowed = self.selected(data)
        if data.get("tag") is not None:
            try:
                return await self.check_ollama(data["tag"], client, allowed, installed_only=data.get("installedOnly") is True)
            except ValueError:
                raise web.HTTPBadRequest()
        if data.get("repo") is not None:
            entry, allowed = await self.public_entry(data, client)
        else:
            if not self.engine or not isinstance(data.get("id"), str):
                raise web.HTTPBadRequest()
            entry = self.engine.store.entries.get(data["id"])
            if not entry:
                raise web.HTTPBadRequest()
        return await self.check_entry(entry, client, allowed)

    @staticmethod
    def require_preflight(info, expected=None, *, key="revision"):
        if not info.get("verified"):
            raise web.HTTPConflict(text=info.get("error", "unverified_model_files"))
        if expected is not None and info.get(key) != expected:
            raise web.HTTPConflict(text="model_manifest_changed")
        if not info.get("resourcesFit"):
            raise web.HTTPConflict(text="insufficient_disk" if not info.get("diskFits") else "insufficient_vram")

    async def request(self, data, client):
        if self.request_lock.locked():
            raise web.HTTPConflict(text="model_operation_busy")
        async with self.request_lock:
            try:
                async with asyncio.timeout(30):
                    return await self._request(data, client)
            except TimeoutError:
                raise web.HTTPServiceUnavailable(text="model_source_unreachable")

    async def _request(self, data, client):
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
            if self.task or (self.jobs.locks.get("ollama") and self.jobs.locks["ollama"].locked()):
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
            if self.task or (action != "ollama_pull" and self.jobs.locks.get("ollama") and self.jobs.locks["ollama"].locked()):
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
            expected_digest = None
            expected_size = None
            if action in ("ollama_pull", "ollama_install_start", "ollama_start"):
                info = await self.check_ollama(tag, client, self.selected(data), installed_only=action == "ollama_start")
                self.require_preflight(info, data.get("digest"), key="digest")
                if action != "ollama_pull" and not info.get("startReady"):
                    raise web.HTTPConflict(text="insufficient_vram")
                expected_digest = info["digest"]
                expected_size = info["size"]
            self.action, self.item, self.error = action, tag or "ollama", None
            self.runtime_kind = "ollama"
            self.stage, self.stage_ar = action, "جارٍ تنفيذ أمر Ollama على السيرفر"
            self.task = asyncio.create_task(self.execute_ollama(action, tag, client, expected_digest, self.selected(data), expected_size))
            self.task.add_done_callback(self.clear)
            return

        if action in ("hf_download", "hf_install_start"):
            if not self.engine:
                raise web.HTTPConflict(text="llama_engine_not_configured")
            if self.task or self.jobs.locks["llama"].locked():
                raise web.HTTPConflict()
            entry, allowed = await self.public_entry(data, client)
            active = self.engine.provider.model if self.engine.provider.verified else None
            if active and action == "hf_install_start":
                raise web.HTTPConflict()
            try:
                allocation(self.engine.pool, entry, allowed)
            except ValueError:
                raise web.HTTPConflict()
            info = await self.check_entry(entry, client, allowed)
            self.require_preflight(info, data.get("revision"))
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
        if action in ("download", "install_start", "start"):
            info = await self.check_entry(store.entries[name], client, allowed)
            self.require_preflight(info)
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
    "model_source_unavailable",
    "model_source_unreachable",
    "unverified_model_files",
    "unsupported_model_manifest",
    "unsupported_ollama_registry",
    "model_not_installed",
    "model_manifest_changed",
    "ollama_stop_failed",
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
    if source != "huggingface":
        raise web.HTTPBadRequest()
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
    params = {"page_size": 20, "page_number": 1, "search": query}
    try:
        async with client.get(
            "https://modelscope.cn/openapi/v1/models",
            params=params, allow_redirects=False, timeout=12,
        ) as response:
            if response.status != 200:
                raise web.HTTPBadGateway()
            payload = await response.json()
        if payload.get("success") is not True:
            raise web.HTTPBadGateway()
        models = payload["data"]["models"]
        if not isinstance(models, list):
            raise web.HTTPBadGateway()
        result = []
        for row in models[:20]:
            if not isinstance(row, dict):
                continue
            repo_id = row.get("id")
            if not isinstance(repo_id, str) or not _REPO_RE.fullmatch(repo_id) or ".." in repo_id:
                continue
            tags = [str(t) for t in (row.get("tags") or [])][:40]
            if "gguf" not in repo_id.lower() and "library:gguf" not in tags:
                continue
            tasks = row.get("tasks") or []
            result.append(dict(
                id=repo_id, revision=None, task=str(tasks[0]) if tasks else "text-generation",
                tags=tags, files=[], source="modelscope", uncensored=_is_uncensored(repo_id, tags),
            ))
        return result
    except (TimeoutError, OSError, ValueError, TypeError, KeyError, AttributeError, aiohttp.ClientError):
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
        base = f"https://modelscope.cn/api/v1/models/{quote(repo, safe='/')}"
        async with client.get(base + "/revisions", allow_redirects=False, timeout=10) as resp:
            if resp.status != 200:
                raise web.HTTPBadGateway()
            revisions = await resp.json()
        branches = revisions["Data"]["RevisionMap"]["Branches"]
        default = next((branch for branch in branches if branch.get("Revision") == "master"), None)
        if not default:
            default = next((branch for branch in branches if branch.get("Revision") == "main"), None)
        revision = (default or {}).get("Sha", "")
        if not re.fullmatch(r"[0-9a-f]{40}", revision):
            raise web.HTTPBadGateway()
        async with client.get(base + "/repo/files", params={"Revision": revision, "Recursive": "True"},
                              allow_redirects=False, timeout=10) as resp:
            if resp.status != 200:
                raise web.HTTPBadGateway()
            payload = await resp.json()
        if payload.get("Code") != 200:
            raise web.HTTPBadGateway()
        files = payload["Data"]["Files"]
        raw_files = []
        for f in files:
            if not isinstance(f, dict) or f.get("Type") != "blob":
                continue
            path = str(f.get("Path") or f.get("Name") or "")
            if not path.endswith(".gguf"):
                continue
            sha = str(f.get("Sha256") or "")
            raw_files.append({"path": path, "size": int(f.get("Size") or 0), "sha256": sha})
        variants = _build_variants(raw_files, pool=pool, allowed=allowed)
        # The model's public license is metadata; it is not inferred from name.
        async with client.get(base, allow_redirects=False, timeout=10) as resp:
            if resp.status != 200:
                raise web.HTTPBadGateway()
            meta = (await resp.json())["Data"]
        tags = [str(t) for t in (meta.get("Tags") or [])][:40]
        return {
            "id": repo,
            "source": "modelscope",
            "revision": revision,
            "task": "text-generation",
            "license": str(meta.get("License") or "غير محدد")[:48],
            "tags": tags,
            "uncensored": _is_uncensored(repo, tags),
            "variants": variants,
        }
    except web.HTTPException:
        raise
    except (TimeoutError, OSError, ValueError, TypeError, KeyError, AttributeError, aiohttp.ClientError):
        raise web.HTTPBadGateway()

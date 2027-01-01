"""Private model manager. Only a host administrator can add trusted revisions."""

import asyncio
import json
import os
from pathlib import Path

from aiohttp import web
from .hub import Catalog, Engine, allocation
from .model_library import approved_models, preview


def configured(pool):
    path = os.getenv("COLAB_MODEL_MANIFEST")
    # Preserve an administrator's explicit catalog exactly. The built-in catalog
    # is used only when a pinned engine has been configured on this server.
    if not path and not (os.getenv("COLAB_LLAMA_BIN") and os.getenv("COLAB_LLAMA_SHA256")):
        return None
    root = Path(os.environ.get("COLAB_MODEL_DIR", Path.home() / ".colab-super" / "models"))
    entries = json.loads(Path(path).read_text()) if path else approved_models()
    return Engine(pool, Catalog(root, entries))


class Manager:
    def __init__(self, engine, jobs):
        self.engine = engine
        self.jobs = jobs
        self.task = None
        self.action = self.item = self.error = None

    def notify(self):
        self.engine.pool.publish("llama", self.jobs.describe(self.engine.provider))

    def status(self,allowed=None):
        engine = self.engine
        if engine is None:
            return dict(configured=False, models=[], library=preview(), engineState="setup_required")
        models = []
        for e in engine.store.entries.values():
            try:
                devices = list(allocation(engine.pool, e, allowed))
            except ValueError:
                devices = []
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
                    **engine.store.status(e),
                    devices=devices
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
        )

    async def execute(self, action, entry, client, allowed):
        engine = self.engine
        try:
            if action == "download":
                await engine.store.download(entry, client)
            elif action == "install_start":
                # A single approved job survives client UI closure. The store
                # verifies the complete pinned file before the engine can load;
                # Engine.load independently checks device allocation again.
                await engine.store.download(entry, client)
                async with self.jobs.locks["llama"]:
                    await engine.load(entry, client, allowed)
            elif action == "delete":
                engine.store.delete(entry)
            elif action == "start":
                async with self.jobs.locks["llama"]:
                    await engine.load(entry, client, allowed)
            elif action == "benchmark":
                async with self.jobs.locks["llama"]:
                    await engine.benchmark(client, allowed)
            elif action == "stop":
                async with self.jobs.locks["llama"]:
                    await engine.stop()
        except asyncio.CancelledError:
            self.error = "operation_cancelled"
            raise
        except (ValueError, OSError, RuntimeError, KeyError) as exc:
            code = str(exc)
            self.error = (
                code
                if code
                in {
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
                }
                else "check_engine_and_files"
            )
        except Exception:
            self.error = "operation_failed"
        finally:
            engine.store.speed.clear()
            self.notify()

    def clear(self, task):
        if task is self.task:
            self.task = self.action = self.item = None

    def selected(self, data):
        ids = data.get("devices")
        if ids is not None and (not isinstance(ids,list) or len(ids)>64 or
                any(type(i) is not int or i<0 for i in ids) or len(ids)!=len(set(ids))):
            raise web.HTTPBadRequest()
        return ids

    async def request(self, data, client):
        if not self.engine or data.get("epoch") != self.engine.pool.epoch:
            raise web.HTTPConflict()
        store = self.engine.store
        action = data.get("action")
        name = data.get("id")
        if (
            not isinstance(name, str)
            or name not in store.entries
            or action not in ("download", "install_start", "start", "stop", "cancel", "delete", "benchmark")
        ):
            raise web.HTTPBadRequest()
        if action == "cancel":
            if self.task and self.item == name and self.action in ("download", "install_start", "start"):
                self.task.cancel()
                await asyncio.gather(self.task, return_exceptions=True)
            return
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
        if action in ("start","download","install_start"):
            try:
                allocation(self.engine.pool, store.entries[name], allowed)
            except ValueError:
                raise web.HTTPConflict()
        self.action, self.item, self.error = action, name, None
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
                (not engine.provider.verified and self.action not in ("start","install_start","stop"))
                or engine.lease not in engine.pool.claims
                or (engine.process and engine.process.returncode is not None)
            )
        ):
            if self.action in ("start","install_start") and self.task:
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


async def search_public(client, query):
    """Metadata only. Search terms require an explicit action in the client."""
    if not isinstance(query, str) or not 1 <= len(query.strip()) <= 100:
        raise web.HTTPBadRequest()
    params = dict(search=query.strip(), filter="gguf", limit=20, full="true")
    try:
        async with client.get(
            "https://huggingface.co/api/models", params=params, allow_redirects=False, timeout=12
        ) as response:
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
                result.append(
                    dict(
                        id=row["id"],
                        revision=row.get("sha"),
                        task=row.get("pipeline_tag"),
                        tags=row.get("tags", [])[:40],
                        files=files[:30],
                    )
                )
        return result
    except (TimeoutError, OSError, ValueError, TypeError, KeyError, AttributeError):
        raise web.HTTPBadGateway()

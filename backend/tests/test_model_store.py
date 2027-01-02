"""Store regression tests: source claims must not grant download permission."""
import unittest
from unittest.mock import MagicMock
from aiohttp import web

from backend.hub_api import _build_variants, search_public


class ModelStoreRegressions(unittest.IsolatedAsyncioTestCase):
    def test_unhashed_and_bad_path_variants_are_not_offerable(self):
        raw = [
            {"path": "valid-Q4_K_M.gguf", "size": 100, "sha256": "a" * 64},
            {"path": "unhashed.gguf", "size": 100},
            {"path": "../traversal.gguf", "size": 100, "sha256": "b" * 64},
        ]
        offers = _build_variants(raw)
        self.assertEqual([offer["file"] for offer in offers], ["valid-Q4_K_M.gguf"])

    async def test_unknown_search_source_is_rejected_without_network(self):
        client = MagicMock()
        with self.assertRaises(web.HTTPBadRequest):
            await search_public(client, "qwen", source="unknown")
        client.get.assert_not_called()

import asyncio
import hashlib
import json
import tempfile
from pathlib import Path
from unittest.mock import AsyncMock, patch


from backend.chat_jobs import ChatJobs
from backend.hub import Catalog, Engine
from backend.hub_api import Manager, inspect_public_repo
from backend.model_preflight import (
    ollama_manifest, plan, registry_manifest_url, verify_gguf_source,
)
from backend.pool import Pool, parse_cards
from backend.tests.test_hub import ENTRY


class _Content:
    def __init__(self, value):
        self.value = value

    async def readexactly(self, amount):
        if len(self.value) < amount:
            raise asyncio.IncompleteReadError(self.value, amount)
        return self.value[:amount]

    async def iter_chunked(self, amount):
        for i in range(0, len(self.value), amount):
            yield self.value[i:i + amount]


class _Response:
    def __init__(self, code=200, data=b"", headers=None, payload=None):
        self.status = code
        self.headers = headers or {}
        self.content = _Content(data)
        self.payload = payload

    async def __aenter__(self):
        return self

    async def __aexit__(self, *_):
        return False

    async def json(self):
        return self.payload


class ModelSourcePreflight(unittest.IsolatedAsyncioTestCase):
    async def test_pinned_gguf_requires_correct_range_header_and_magic(self):
        client = MagicMock()
        for response, code in (
            (_Response(404), "model_source_unavailable"),
            (_Response(200, b"GGUF"), "unverified_model_files"),
            (_Response(206, b"GGUF", {"Content-Range": "bytes 0-3/999"}), "unverified_model_files"),
            (_Response(206, b"FAKE", {"Content-Range": "bytes 0-3/8"}), "unverified_model_files"),
        ):
            client.get.return_value = response
            with self.assertRaisesRegex(ValueError, code):
                await verify_gguf_source(client, ENTRY)
        client.get.return_value = _Response(206, b"GGUF", {"Content-Range": "bytes 0-3/8"})
        await verify_gguf_source(client, ENTRY)
        self.assertEqual(client.get.call_args.kwargs["headers"]["Range"], "bytes=0-3")
        self.assertIn("/resolve/" + "a" * 40, client.get.call_args.args[0])

    async def test_ollama_manifest_checks_every_blob_and_blocks_redirect(self):
        root = registry_manifest_url("qwen2.5-coder:7b")
        self.assertEqual(root, "https://registry.ollama.ai/v2/library/qwen2.5-coder/manifests/7b")
        for bad in ("localhost:1234/model:tag", "localhost/model:tag", "bad/../model", "x:cloud", "foo.example/a/b:tag", "foo.example/a:tag"):
            with self.assertRaises(ValueError):
                registry_manifest_url(bad)
        model = dict(mediaType="application/vnd.ollama.image.model", digest="sha256:"+"b"*64, size=50)
        config = dict(mediaType="application/vnd.docker.container.image.v1+json",
                      digest="sha256:"+"c"*64, size=5)
        raw = json.dumps(dict(schemaVersion=2, layers=[model], config=config)).encode()
        client = MagicMock()
        client.get.return_value = _Response(data=raw)
        seen = []
        def head(url, **_):
            seen.append(url)
            return _Response(headers={"Content-Length": "50" if url.endswith(model["digest"]) else "5"})
        client.head.side_effect = head
        checked = await ollama_manifest(client, "qwen2.5-coder:7b")
        self.assertEqual(checked, dict(size=55, digest=hashlib.sha256(raw).hexdigest(), layerCount=2))
        self.assertEqual(len(seen), 2)
        client.head.side_effect = lambda *_a, **_k: _Response(307, headers={"Location":"http://127.0.0.1/private"})
        with self.assertRaisesRegex(ValueError, "unverified_model_files"):
            await ollama_manifest(client, "qwen2.5-coder:7b")
        self.assertTrue(all("127.0.0.1" not in args.args[0] for args in client.head.call_args_list))
        client.get.return_value = _Response(404)
        with self.assertRaisesRegex(ValueError, "model_source_unavailable"):
            await ollama_manifest(client, "missing:tag")

    async def test_modelscope_official_search_and_immutable_revision(self):
        calls = []
        sha = "a" * 40
        def get(url, **kwargs):
            calls.append((url, kwargs))
            if url.endswith("/openapi/v1/models"):
                return _Response(payload={"success":True,"data":{"models":[
                    {"id":"owner/test-GGUF","tasks":["text-generation"],"tags":["library:gguf"]}]}})
            if url.endswith("/revisions"):
                return _Response(payload={"Data":{"RevisionMap":{"Branches":[{"Revision":"master","Sha":sha}]}}})
            if url.endswith("/repo/files"):
                self.assertEqual(kwargs["params"]["Revision"], sha)
                return _Response(payload={"Code":200,"Data":{"Files":[
                    {"Type":"blob","Path":"model.gguf","Size":8,"Sha256":"c"*64,"Revision":"b"*40}]}})
            return _Response(payload={"Data":{"License":"mit"}})
        client = MagicMock()
        client.get.side_effect = get
        rows = await search_public(client,"test",source="modelscope")
        self.assertEqual(rows[0]["id"], "owner/test-GGUF")
        info = await inspect_public_repo(client,"owner/test-GGUF",source="modelscope")
        self.assertEqual(info["revision"], sha)
        self.assertEqual(info["license"], "mit")
        self.assertEqual(info["variants"][0]["files"][0]["sha256"], "c"*64)

    def test_resource_plan_never_uses_unselected_or_busy_card_and_checks_disk(self):
        pool = Pool("a")
        pool.update(parse_cards("0, GPU-a, T4, 16000, 15000\n1, GPU-b, T4, 16000, 15000"))
        model = 10 * 2**30
        self.assertFalse(plan(pool,[0],model,disk_free=1,required=12000)["resourcesFit"])
        self.assertFalse(plan(pool,[0],model,disk_free=20*2**30,required=15000)["resourcesFit"])
        result = plan(pool,[0,1],model,disk_free=20*2**30,required=15000)
        self.assertTrue(result["resourcesFit"])
        self.assertEqual(result["cardsNeeded"],2)
        pool.acquire([1])
        self.assertFalse(plan(pool,[0,1],model,disk_free=20*2**30,required=15000)["resourcesFit"])


class ModelStoreManager(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        pool = Pool("a")
        pool.update(parse_cards("0, GPU-a, T4, 16000, 15000"))
        self.engine = Engine(pool, Catalog(Path(tmp.name), [ENTRY]))
        self.jobs = ChatJobs(pool, {"llama": self.engine.provider}, {"llama": asyncio.Lock()}, False)
        self.addAsyncCleanup(self.jobs.close)
        self.manager = Manager(self.engine, self.jobs)
        self.addAsyncCleanup(self.manager.close)
        self.engine.store.download = AsyncMock()
        self.payload = dict(epoch=pool.epoch, id="demo", action="download", devices=[0])

    async def test_missing_source_rejected_before_any_mutation(self):
        client = MagicMock()
        client.get.return_value = _Response(404)
        result = await self.manager.preflight(self.payload, client)
        self.assertFalse(result["verified"])
        self.assertEqual(result["error"], "model_source_unavailable")
        with self.assertRaises(web.HTTPConflict):
            await self.manager.request(self.payload, client)
        self.engine.store.download.assert_not_awaited()
        self.assertIsNone(self.manager.task)

    async def test_insufficient_disk_rejected_before_any_mutation(self):
        client = MagicMock()
        client.get.return_value = _Response(206, b"GGUF", {"Content-Range":"bytes 0-3/8"})
        with patch("backend.hub_api._disk_free_bytes", return_value=0):
            result = await self.manager.preflight(self.payload, client)
            self.assertTrue(result["verified"])
            self.assertFalse(result["resourcesFit"])
            self.assertFalse(result["diskFits"])
            with self.assertRaises(web.HTTPConflict):
                await self.manager.request(self.payload, client)
        self.engine.store.download.assert_not_awaited()

    async def test_mutations_serialized_during_preflight(self):
        started, proceed = asyncio.Event(), asyncio.Event()
        async def pause(*_):
            started.set()
            await proceed.wait()
        with patch("backend.hub_api.verify_gguf_source", side_effect=pause):
            pending = asyncio.create_task(self.manager.request(self.payload, None))
            await started.wait()
            with self.assertRaises(web.HTTPConflict):
                await self.manager.request(self.payload, None)
            proceed.set()
            await pending
            await self.manager.task
        self.engine.store.download.assert_awaited_once()

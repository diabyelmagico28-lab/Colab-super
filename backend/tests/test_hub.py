import asyncio
import hashlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch
from backend.hub import Catalog, allocation, Engine
from backend.pool import Pool, parse_cards

SAMPLE = b"GGUFtest"
ENTRY = dict(
    id="demo",
    repo="org/test",
    revision="a" * 40,
    files=[dict(name="demo.gguf", sha256=hashlib.sha256(SAMPLE).hexdigest(), size=len(SAMPLE))],
    context=4096,
    kvBytesPerToken=4096,
    overheadMiB=1024,
    license="test",
    quant="Q4",
    language="ar",
)


class Hub(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.root = Path(d.name)
        self.store = Catalog(self.root, [ENTRY])
        self.pool = Pool("local")
        self.pool.update(parse_cards("0, GPU-a, T4, 16000, 12000\n1, GPU-b, T4, 16000, 12000"))

    def test_fit(self):
        self.assertEqual(len(allocation(self.pool, ENTRY)), 1)
        huge = dict(ENTRY, overheadMiB=14000)
        self.assertEqual(len(allocation(self.pool, huge)), 2)
        self.pool.acquire([0])
        with self.assertRaises(ValueError):
            allocation(self.pool, huge)
        with self.assertRaises(ValueError):
            allocation(self.pool, dict(ENTRY, overheadMiB=50000))

    def test_manifest_and_corruption(self):
        for bad in [
            dict(ENTRY, revision="main"),
            dict(ENTRY, id="../x"),
            dict(ENTRY, files=[dict(ENTRY["files"][0], name="../a.gguf")]),
        ]:
            with self.assertRaises(ValueError):
                Catalog(self.root, [bad])
        self.store.path(ENTRY, 0).write_bytes(b"GGUFfail")
        with self.assertRaises(ValueError):
            self.store.verify(ENTRY)
        self.store.path(ENTRY, 0).write_bytes(SAMPLE)
        self.store.verify(ENTRY)

    async def test_failed_load_releases_lease(self):
        self.store.path(ENTRY, 0).write_bytes(SAMPLE)
        engine = Engine(self.pool, self.store)
        with patch.object(engine, "spawn", new=AsyncMock(side_effect=OSError)):
            with self.assertRaises(OSError):
                await engine.load(ENTRY, None)
        self.assertFalse(engine.provider.verified)
        self.assertFalse(self.pool.claims)

    async def test_engine_probe_busy_loss_and_release(self):
        import aiohttp
        from aiohttp import web
        from unittest.mock import Mock
        from backend.tests.chat_fixture import serve
        from backend.hub_api import Manager
        from backend.chat_jobs import ChatJobs

        engine = Engine(self.pool, self.store)
        jobs = ChatJobs(self.pool, {"llama": engine.provider}, {"llama": asyncio.Lock()}, False)
        manager = Manager(engine, jobs)
        self.store.path(ENTRY, 0).write_bytes(SAMPLE)
        app = web.Application()

        async def models(_):
            return web.json_response({"data": [{"id": "demo"}]})

        async def respond(request):
            payload = await request.json()
            self.assertEqual(payload["model"], "demo")
            self.assertNotIn("provider", payload)
            return web.Response(
                text='data: {"choices":[{"delta":{"content":"OK"},"finish_reason":"stop"}]}\n\n'
            )

        async def bench(request):
            self.assertEqual((await request.json())["seed"], 41)
            return web.json_response(dict(timings=dict(predicted_n=18, predicted_per_second=7.2)))

        app.router.add_post("/completion", bench)
        app.router.add_get("/models", models)
        app.router.add_post("/chat/completions", respond)
        runner, url = await serve(app)
        self.addAsyncCleanup(runner.cleanup)
        self.addAsyncCleanup(jobs.close)
        self.addAsyncCleanup(manager.close)

        async def spawn(entry):
            engine.provider.base = url
            engine.secret = self.root / "unused"
            engine.process = Mock(returncode=None, wait=AsyncMock())

        engine.spawn = spawn
        engine.usage = AsyncMock(return_value={"GPU-a": 1100})
        data = dict(epoch=self.pool.epoch, id="demo", action="start")
        async with aiohttp.ClientSession() as client:
            await manager.request(data, client)
            self.assertFalse(engine.provider.verified)
            with self.assertRaises(web.HTTPConflict):
                await manager.request(data, client)
            await manager.task
            self.assertEqual(manager.status()["active"], "demo")
            self.assertEqual(len(self.pool.claims), 1)
            for blocked in ([], None):
                with self.assertRaises(web.HTTPConflict):
                    await manager.request(dict(data, action="benchmark", devices=blocked), client)
                self.assertIsNone(manager.task)
            await manager.request(dict(data, action="benchmark", devices=list(engine.devices)), client)
            await manager.task
            self.assertEqual(engine.metrics["tokensPerSecond"], 7.2)
            async with jobs.locks["llama"]:
                with self.assertRaises(web.HTTPConflict):
                    await manager.request(dict(data, action="stop"), client)
            self.pool.update({})
            await manager.monitor()
            self.assertIsNone(manager.status()["active"])
            self.assertFalse(self.pool.claims)

    async def test_resume_download(self):
        from unittest.mock import MagicMock

        async def blocks(_):
            yield SAMPLE[4:]

        client = MagicMock()
        response = client.get.return_value.__aenter__.return_value
        response.status = 206
        response.headers = {"Content-Range": "bytes 4-7/8"}
        response.content.iter_chunked = blocks
        self.store.path(ENTRY, 0).with_suffix(".part").write_bytes(SAMPLE[:4])
        await self.store.download(ENTRY, client)
        self.assertEqual(client.get.call_args.kwargs["headers"]["Range"], "bytes=4-")
        self.store.verify(ENTRY)
        self.store.delete(ENTRY)
        self.assertEqual(self.store.status(ENTRY)["received"], 0)

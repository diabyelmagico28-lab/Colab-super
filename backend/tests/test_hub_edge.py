from unittest import IsolatedAsyncioTestCase
from unittest.mock import MagicMock, AsyncMock
from pathlib import Path
import tempfile
from backend.tests.test_hub import ENTRY, SAMPLE
from backend.hub import Catalog, Engine
from backend.hub_api import Manager
from backend.pool import Pool, parse_cards


class HubEdge(IsolatedAsyncioTestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.store = Catalog(Path(temp.name), [ENTRY])
        self.file = self.store.path(ENTRY, 0)

    def test_empty_file_does_not_block_repair(self):
        self.file.touch()
        self.assertFalse(self.store.status(ENTRY)["present"])

    async def test_short_http_response_keeps_prefix(self):
        async def blocks(_):
            yield SAMPLE[:5]

        client = MagicMock()
        response = client.get.return_value.__aenter__.return_value
        response.status = 200
        response.content.iter_chunked = blocks
        with self.assertRaises(ValueError):
            await self.store.download(ENTRY, client)
        self.assertEqual(self.store.status(ENTRY)["received"], 5)

    async def test_disabled_provider_can_release_its_engine(self):
        import asyncio
        from backend.chat_jobs import ChatJobs

        pool = Pool("lab")
        pool.update(parse_cards("0, GPU-a, T4, 16000, 12000"))
        engine = Engine(pool, self.store)
        jobs = ChatJobs(pool, {"llama": engine.provider}, {"llama": asyncio.Lock()}, False)
        self.addAsyncCleanup(jobs.close)
        manager = Manager(engine, jobs)
        self.addAsyncCleanup(manager.close)
        engine.provider.model = "demo"
        engine.lease = pool.acquire([0])
        engine.process = MagicMock(returncode=None, wait=AsyncMock())
        engine.provider.verified = False
        await manager.monitor()
        self.assertFalse(pool.claims)
        self.assertIsNone(engine.process)

    async def test_model_may_not_use_card_outside_client_selection(self):
        import asyncio
        from aiohttp import web
        from backend.chat_jobs import ChatJobs

        pool = Pool("lab")
        pool.update(parse_cards("0, GPU-a, T4, 16000, 12000\n1, GPU-b, T4, 16000, 12000"))
        engine = Engine(pool, self.store)
        jobs = ChatJobs(pool, {"llama": engine.provider}, {"llama": asyncio.Lock()}, False)
        self.addAsyncCleanup(jobs.close)
        manager = Manager(engine, jobs)
        self.addAsyncCleanup(manager.close)
        for selection in ([], [True], [1, 1], [3]):
            with self.assertRaises((web.HTTPBadRequest, web.HTTPConflict)):
                await manager.request(
                    dict(epoch=pool.epoch, id="demo", action="start", devices=selection), None
                )
        self.assertEqual(manager.status([0])["models"][0]["devices"], [0])

    async def test_install_start_downloads_then_loads_and_stops_on_download_failure(self):
        import asyncio
        from backend.chat_jobs import ChatJobs
        pool = Pool("lab")
        pool.update(parse_cards("0, GPU-a, T4, 16000, 12000"))
        engine = Engine(pool, self.store)
        jobs = ChatJobs(pool, {"llama": engine.provider}, {"llama": asyncio.Lock()}, False)
        self.addAsyncCleanup(jobs.close)
        manager = Manager(engine, jobs)
        self.addAsyncCleanup(manager.close)
        order = []
        async def download(*_):
            order.append("download")
        async def load(*_):
            order.append("load")
        engine.store.download = AsyncMock(side_effect=download)
        engine.load = AsyncMock(side_effect=load)
        manager.check_entry = AsyncMock(return_value={"verified": True, "resourcesFit": True})
        payload = dict(epoch=pool.epoch, id="demo", action="install_start", devices=[0])
        await manager.request(payload, None)
        task = manager.task
        await task
        await asyncio.sleep(0)
        self.assertEqual(order, ["download", "load"])
        self.assertIsNone(manager.error)
        self.assertIsNone(manager.task)
        engine.store.download = AsyncMock(side_effect=ValueError("checksum_mismatch"))
        engine.load.reset_mock()
        await manager.request(payload, None)
        await manager.task
        await asyncio.sleep(0)
        self.assertEqual(manager.error, "checksum_mismatch")
        engine.load.assert_not_awaited()

    async def test_install_start_never_replaces_active_model_or_uses_unselected_gpu(self):
        import asyncio
        from aiohttp import web
        from backend.chat_jobs import ChatJobs
        pool = Pool("lab")
        pool.update(parse_cards("0, GPU-a, T4, 16000, 12000"))
        engine = Engine(pool, self.store)
        jobs = ChatJobs(pool, {"llama": engine.provider}, {"llama": asyncio.Lock()}, False)
        self.addAsyncCleanup(jobs.close)
        manager = Manager(engine, jobs)
        self.addAsyncCleanup(manager.close)
        engine.store.download = AsyncMock()
        engine.load = AsyncMock()
        manager.check_entry = AsyncMock(return_value={"verified": True, "resourcesFit": True})
        payload = dict(epoch=pool.epoch, id="demo", action="install_start", devices=[0])
        with self.assertRaises(web.HTTPConflict):
            await manager.request(dict(payload, devices=[]), None)
        engine.provider.model, engine.provider.verified = "other", True
        with self.assertRaises(web.HTTPConflict):
            await manager.request(payload, None)
        engine.store.download.assert_not_awaited()
        engine.load.assert_not_awaited()


    async def test_one_click_cancel_during_download_does_not_load(self):
        import asyncio
        from backend.chat_jobs import ChatJobs
        pool = Pool("lab")
        pool.update(parse_cards("0, GPU-a, T4, 16000, 12000"))
        engine = Engine(pool, self.store)
        jobs = ChatJobs(pool, {"llama": engine.provider}, {"llama": asyncio.Lock()}, False)
        self.addAsyncCleanup(jobs.close)
        manager = Manager(engine, jobs)
        self.addAsyncCleanup(manager.close)
        started = asyncio.Event()
        async def download(*_):
            started.set()
            await asyncio.Event().wait()
        engine.store.download = AsyncMock(side_effect=download)
        engine.load = AsyncMock()
        manager.check_entry = AsyncMock(return_value={"verified": True, "resourcesFit": True})
        payload = dict(epoch=pool.epoch, id="demo", action="install_start", devices=[0])
        await manager.request(payload, None)
        await asyncio.wait_for(started.wait(), 2)
        await manager.request(dict(payload, action="cancel"), None)
        await asyncio.sleep(0)
        engine.load.assert_not_awaited()
        self.assertEqual(manager.error,"operation_cancelled")
        self.assertIsNone(manager.task)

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

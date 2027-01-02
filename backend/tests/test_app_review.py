import unittest
from unittest.mock import AsyncMock, patch
from aiohttp.test_utils import AioHTTPTestCase
from backend.pool import Pool, parse_cards
from backend.server import create_app


class Review(AioHTTPTestCase):
    auth = {"Authorization": "Bearer " + "x" * 32}

    async def get_application(self):
        self.pool = Pool("lab")
        initial = parse_cards("0, GPU-A, T4, 1000, 900\n1, GPU-B, T4, 1000, 900")
        with patch("backend.server.Pool", return_value=self.pool):
            return create_app("lab", "x"*32, probe=AsyncMock(return_value=initial), providers={})

    async def test_reindex_keeps_offline_event_but_not_duplicate_identity(self):
        self.pool.update(parse_cards("0, GPU-B, T4, 1000, 900"))
        offline = await self.client.get("/v1/gpu-1/events", headers=self.auth)
        self.assertEqual((await offline.json())["events"][-1]["state"]["status"], "offline")
        hello = await self.client.get("/v1/hello?api=3&nonce=" + "b"*32)
        challenge = (await hello.json())["challenge"]
        r = await self.client.get("/v1/sessions?challenge="+challenge, headers=self.auth)
        data = await r.json()
        self.assertEqual(set(data["channels"]), {"gpu-0"})
        self.assertEqual(data["channels"]["gpu-0"]["state"]["uuid"], "GPU-B")

    async def test_invalid_text_does_not_claim_request(self):
        key = "chat-"+"c"*32
        for field in ("content", "provider", "model"):
            with self.subTest(field=field):
                row = dict(epoch=self.pool.epoch, provider="ollama", model="demo",
                           messages=[dict(role="user", content="hello")])
                target = row["messages"][0] if field == "content" else row
                target[field] = chr(0xd800)
                r = await self.client.post("/v1/chat/"+key+"/start", json=row, headers=self.auth)
                self.assertEqual(r.status, 400)
                self.assertEqual((await self.client.get("/v1/"+key+"/events", headers=self.auth)).status,404)

    async def test_malformed_media_charset(self):
        headers = {**self.auth, "Content-Type": "application/json; charset=unknown-charset"}
        r = await self.client.post("/v1/reserve", data=b'{"devices":[0]}', headers=headers)
        self.assertEqual(r.status, 400)
        self.assertFalse(self.pool.occupied())


class AllocationReview(unittest.TestCase):
    def test_fractional_free_memory_never_allocates_zero_weight(self):
        from backend.hub import allocation
        from backend.tests.test_hub import ENTRY
        pool = Pool("lab")
        pool.update(parse_cards("0, GPU-A, T4, 1001, 151"))
        tiny = dict(ENTRY, files=[dict(size=8)], context=2048, kvBytesPerToken=1, overheadMiB=1)
        with self.assertRaises(ValueError):
            allocation(pool, tiny)

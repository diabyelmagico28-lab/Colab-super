import hashlib
import hmac
from unittest.mock import AsyncMock
from aiohttp.test_utils import AioHTTPTestCase
from backend.server import create_app


class Contract(AioHTTPTestCase):
    async def get_application(self):
        return create_app("host", "a" * 32, probe=AsyncMock(return_value={}), providers={}, strict=True)

    async def test_version_and_proof(self):
        nonce = "c" * 32
        for version in ("1", "2", "4"):
            r = await self.client.get("/v1/hello?nonce=" + nonce + "&api=" + version)
            self.assertEqual(r.status, 426)
        hello = await (await self.client.get("/v1/hello?nonce=" + nonce + "&api=3")).json()

        def sign(s):
            return hmac.new(b"a" * 32, s.encode(), hashlib.sha256).hexdigest()

        scope = f"3|host|{hello['epoch']}|{hello['source']}"
        self.assertEqual(hello["proof"], sign("hello|" + nonce + "|" + scope))
        r = await self.client.post(
            "/v1/reserve", headers={"Authorization": "Bearer " + "a" * 32}, json={"devices": [0]}
        )
        self.assertEqual(r.status, 426)
        r = await self.client.get(
            "/v1/sessions", headers={"Authorization": "Bearer " + sign("session|" + scope)}
        )
        self.assertEqual(r.status, 200)

    async def test_signed_inventory_canonical_order_and_single_use(self):
        import asyncio
        import json
        from backend.pool import parse_cards
        from aiohttp.test_utils import TestClient, TestServer

        cards = parse_cards("0, GPU-z, T4, 1000, 500\n1, GPU-a, T4, 1000, 500")
        app = create_app("host", "a"*32, probe=AsyncMock(return_value=cards), providers={}, strict=True)
        async with TestClient(TestServer(app)) as client:
            nonce = "f"*32
            hello = await (await client.get("/v1/hello?api=3&nonce="+nonce)).json()
            scope = f"3|host|{hello['epoch']}|{hello['source']}"

            def sign(text):
                return hmac.new(b"a"*32, text.encode(), hashlib.sha256).hexdigest()

            headers = {"Authorization": "Bearer " + sign("session|" + scope)}
            challenge = hello["challenge"]
            self.assertRegex(challenge, r"^[a-f0-9]{32}$")
            path = "/v1/sessions?challenge=" + challenge
            first, second = await asyncio.gather(client.get(path, headers=headers),
                                                 client.get(path, headers=headers))
            self.assertEqual(sorted([first.status, second.status]), [200, 409])
            data = await (first if first.status == 200 else second).json()
            ordered = json.dumps([["GPU-a", 1], ["GPU-z", 0]], separators=(",", ":"))
            self.assertTrue(hmac.compare_digest(data["gpuProof"], sign(f"inventory|{nonce}|{challenge}|{scope}|{ordered}")))
            self.assertEqual((await client.get("/v1/hello?api=3&nonce="+nonce)).status, 409)

    async def test_no_unknown_or_malformed_inventory_challenge(self):
        for value, code in [("bad", 400), ("a"*32, 409)]:
            response = await self.client.get("/v1/sessions?challenge="+value,
                                             headers={"Authorization":"Bearer "+"a"*32})
            self.assertEqual(response.status, code)

    async def test_challenge_expiry_does_not_affect_another_session(self):
        from unittest.mock import patch
        headers = {"Authorization": "Bearer " + "a"*32}
        with patch("backend.server.time") as clock:
            clock.monotonic.return_value = 10
            old = await (await self.client.get("/v1/hello?api=3&nonce="+"d"*32)).json()
            clock.monotonic.return_value = 35
            fresh = await (await self.client.get("/v1/hello?api=3&nonce="+"e"*32)).json()
            clock.monotonic.return_value = 40
            for hello, status in [(old, 409), (fresh, 200), (fresh, 409)]:
                r = await self.client.get("/v1/sessions?challenge="+hello["challenge"], headers=headers)
                self.assertEqual(r.status, status)

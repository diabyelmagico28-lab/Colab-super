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
        for version in ("1", "3"):
            r = await self.client.get("/v1/hello?nonce=" + nonce + "&api=" + version)
            self.assertEqual(r.status, 426)
        hello = await (await self.client.get("/v1/hello?nonce=" + nonce + "&api=2")).json()

        def sign(s):
            return hmac.new(b"a" * 32, s.encode(), hashlib.sha256).hexdigest()

        scope = f"2|host|{hello['epoch']}|{hello['source']}"
        self.assertEqual(hello["proof"], sign("hello|" + nonce + "|" + scope))
        r = await self.client.post(
            "/v1/reserve", headers={"Authorization": "Bearer " + "a" * 32}, json={"devices": [0]}
        )
        self.assertEqual(r.status, 426)
        r = await self.client.get(
            "/v1/sessions", headers={"Authorization": "Bearer " + sign("session|" + scope)}
        )
        self.assertEqual(r.status, 200)

import asyncio
import json
import unittest
from unittest.mock import AsyncMock

from aiohttp.test_utils import AioHTTPTestCase

from backend.chat_stream import SYSTEM, stream_text, upstream, unpack
from backend.providers import Provider, ProviderError
from backend.server import create_app

AUTH = {"Authorization": "Bearer " + "x"*32}
KEY = "chat-" + "a"*32
MESSAGES = [{"role": "user", "content": "مرحبا"}]


class StreamResponse:
    status = 200

    def __init__(self, lines):
        self.content = self.read(lines)

    async def read(self, lines):
        for line in lines:
            yield line.encode()

    async def __aenter__(self):
        return self

    async def __aexit__(self, *args):
        return False


class StreamClient:
    def __init__(self, lines):
        self.lines = lines

    def post(self, url, **kwargs):
        self.url, self.params = url, kwargs
        return StreamResponse(self.lines)


class ChatProtocols(unittest.IsolatedAsyncioTestCase):
    async def test_gemini_stream_uses_system_role_and_only_visible_text(self):
        p = Provider("gemini", "dummy", "demo")
        payload = {"candidates": [{"content": {"parts": [
            {"thought": True, "text": "hidden"}, {"text": "العربية"}]}, "finishReason": "STOP"}]}
        client = StreamClient(["data: "+json.dumps(payload)])
        self.assertEqual([x async for x in stream_text(p, client, MESSAGES)], ["العربية"])
        self.assertIn("streamGenerateContent?alt=sse", client.url)
        self.assertEqual(client.params["json"]["systemInstruction"]["parts"][0]["text"], SYSTEM)
        self.assertNotIn("tools", client.params["json"])

    async def test_openrouter_handles_heartbeat_and_done(self):
        p = Provider("openrouter", "dummy", "org/model:free")
        client = StreamClient([": OPENROUTER PROCESSING", "",
                               'data: {"choices":[{"delta":{"content":"abc"}}]}', "data: [DONE]"])
        self.assertEqual([x async for x in stream_text(p, client, MESSAGES)], ["abc"])
        self.assertFalse(client.params["json"]["provider"]["allow_fallbacks"])
        self.assertEqual(client.params["json"]["model"], p.model)

    async def test_truncated_reply_and_tools_rejected(self):
        p = Provider("openrouter", "dummy", "org/model")
        with self.assertRaises(ProviderError):
            _ = [x async for x in stream_text(p, StreamClient([]), MESSAGES)]
        with self.assertRaises(ProviderError):
            unpack("openrouter", {"choices": [{"delta": {"tool_calls": [{"name": "run"}]}}]})
        with self.assertRaises(ProviderError):
            unpack("gemini", {"candidates": [{"finishReason": "SAFETY"}]})

    async def test_ollama_rejects_cloud_model(self):
        with self.assertRaises(ValueError):
            Provider("ollama", "", "demo:cloud")
        p = Provider("ollama", "", "demo")
        p.request = AsyncMock(return_value={"capabilities": ["completion"],
                                           "model_info": {"n": 1}, "remote_host": "other"})
        with self.assertRaises(ProviderError):
            await p.verify(None)
        self.assertFalse(p.verified)

    async def test_model_roles_are_isolated(self):
        turns = MESSAGES + [{"role": "assistant", "content": "جواب"}] + MESSAGES
        _, params = upstream(Provider("gemini", "key", "model"), turns)
        self.assertEqual([m["role"] for m in params["contents"]], ["user", "model", "user"])
        _, params = upstream(Provider("ollama", "", "demo"), turns)
        self.assertEqual(params["messages"][0], {"role": "system", "content": SYSTEM})
        self.assertNotIn("tools", params)


class ChatServer(AioHTTPTestCase):
    async def get_application(self):
        local = Provider("ollama", "", "model")
        cloud = Provider("gemini", "secret", "model")
        local.verified = cloud.verified = True
        self.endpoint = "/v1/chat/"+KEY
        self.calls = 0
        self.release = asyncio.Event()

        async def fake_stream(*args):
            self.calls += 1
            yield "partial"
            await self.release.wait()
            yield " completed"

        from unittest.mock import patch
        patcher = patch("backend.chat_jobs.stream_text", fake_stream)
        patcher.start()
        self.addCleanup(patcher.stop)
        return create_app("lab", "x"*32, probe=AsyncMock(return_value={}),
                          providers={"ollama": local, "gemini": cloud})

    async def options(self):
        info = await (await self.client.get("/v1/sessions", headers=AUTH)).json()
        return dict(epoch=info["epoch"], provider="ollama", model="model", messages=MESSAGES)

    async def start(self, data):
        return await self.client.post(self.endpoint+"/start", json=data, headers=AUTH)

    async def test_idempotent_post_replay_and_private_inventory(self):
        data = await self.options()
        self.assertEqual((await self.start(data)).status, 200)
        self.assertEqual((await self.start(data)).status, 200)
        self.assertEqual(self.calls, 1)
        self.assertEqual((await self.start(dict(data, messages=[dict(role="user", content="x")]))).status, 409)
        self.release.set()
        await asyncio.sleep(0)
        res = await self.client.get("/v1/"+KEY+"/events", headers=AUTH)
        result = await res.json()
        self.assertEqual(result["events"][-1]["state"], dict(text="partial completed", status="done"))
        inventory = await (await self.client.get("/v1/sessions", headers=AUTH)).text()
        self.assertNotIn("partial", inventory)
        self.assertNotIn(KEY, inventory)
        self.assertNotIn("secret", inventory)

    async def test_stop_before_start_does_not_generate(self):
        data = await self.options()
        await self.client.post(self.endpoint+"/stop", json={"epoch": data["epoch"]}, headers=AUTH)
        res = await (await self.start(data)).json()
        self.assertEqual(res["events"][-1]["state"]["status"], "stopped")
        self.assertEqual(self.calls, 0)

    async def test_no_agent_context_or_arbitrary_tool_fields(self):
        data = await self.options()
        for invalid in [dict(data, domain="agent"), dict(data, tools=["shell"]),
                        dict(data, messages=[dict(role="system", content="x")]),
                        dict(data, messages=[dict(role="user", content="x", tool="shell")]),
                        dict(data, messages=[dict(role="user", content="a"*36001)])]:
            self.assertEqual((await self.start(invalid)).status, 400)
        self.assertEqual(self.calls, 0)

    async def test_cloud_opt_in_auth_epoch_and_model_checks(self):
        data = await self.options()
        self.assertEqual((await self.client.post(self.endpoint+"/start", json=data)).status, 401)
        self.assertEqual((await self.start(dict(data, provider="gemini"))).status, 403)
        self.assertEqual((await self.start(dict(data, model="different"))).status, 409)
        self.assertEqual((await self.start(dict(data, epoch="old"))).status, 409)
        self.assertEqual(self.calls, 0)

    async def test_stop_and_repeated_stop_keep_partial_text(self):
        data = await self.options()
        await self.start(data)
        for _ in range(2):
            r = await self.client.post(self.endpoint+"/stop", json={"epoch": data["epoch"]}, headers=AUTH)
            self.assertEqual((await r.json())["events"][-1]["state"],
                             {"text": "partial", "status": "stopped"})
        self.assertEqual(self.calls, 1)

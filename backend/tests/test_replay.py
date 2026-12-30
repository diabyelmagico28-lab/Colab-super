import asyncio
import tempfile
import unittest
from unittest.mock import patch
from aiohttp import web
from backend.chat_jobs import ChatJobs
from backend.providers import Provider
from backend.pool import Pool


class Replay(unittest.IsolatedAsyncioTestCase):
    async def test_expiry_and_restart(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Provider("ollama", "", "test")
            p.verified = True
            calls = []

            async def fake(*args):
                calls.append(1)
                yield "ok"

            key = "chat-" + "e" * 32
            for attempt in range(2):
                pool = Pool("lab")
                jobs = ChatJobs(pool, {"ollama": p}, {"ollama": asyncio.Lock()}, False, tmp + "/jobs.db")
                data = dict(
                    epoch=pool.epoch,
                    provider="ollama",
                    model="test",
                    messages=[dict(role="user", content="test")],
                )
                with patch("backend.chat_jobs.stream_text", fake):
                    if not attempt:
                        j = jobs.submit(key, data, None)
                        await j.task
                        j.finished -= 899
                        self.assertIs(jobs.submit(key, data, None), j)
                        j.finished -= 2
                    with self.assertRaises(web.HTTPGone):
                        jobs.submit(key, data, None)
                    await jobs.close()
            self.assertEqual(len(calls), 1)

    async def test_concurrent_start_drop_before_final_and_resume(self):
        import aiohttp, sys, secrets

        proc = await asyncio.create_subprocess_exec(
            sys.executable, "-m", "backend.tests.chat_fixture", stdout=-1
        )
        try:
            url, token = (await proc.stdout.readline()).decode().split()
            async with aiohttp.ClientSession(headers={"Authorization": "Bearer " + token}) as client:

                async def get(path):
                    return await (await client.get(url + "/v1/" + path)).json()

                epoch = (await get("sessions"))["epoch"]
                self.assertEqual((await client.post(url + "/v1/providers/ollama/verify")).status, 200)
                prompt = "مرحبا " * 470 + "Hello **test**\n```dart\nprint(1);\n```"
                key = "chat-" + secrets.token_hex(16)
                data = dict(
                    epoch=epoch,
                    provider="ollama",
                    model="fixture",
                    messages=[dict(role="user", content=prompt)],
                )

                async def post():
                    return await client.post(url + "/v1/chat/" + key + "/start", json=data)

                results = await asyncio.gather(post(), post())
                self.assertEqual([r.status for r in results], [200, 200])
                async with client.ws_connect(url + "/v1/" + key + "/ws") as ws:
                    async with asyncio.timeout(4):
                        while True:
                            ev = (await ws.receive_json())["events"][-1]
                            if ev["state"]["text"]:
                                break
                    self.assertEqual(ev["state"]["status"], "streaming")
                    await asyncio.sleep(0.5)
                await asyncio.sleep(0.35)
                result = (await get(key + "/events?epoch=" + epoch + "&lastEventId=" + str(ev["id"])))[
                    "events"
                ]
                self.assertEqual(len(result), 1)
                self.assertEqual(
                    result[0]["state"], dict(status="done", text="البداية " + prompt + " #1 history=0")
                )
        finally:
            proc.terminate()
            await proc.wait()

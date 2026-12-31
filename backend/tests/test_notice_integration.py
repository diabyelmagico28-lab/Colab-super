"""Independent source-exact integration checks. Real loopback HTTP/TLS, no vendors."""
import asyncio
import json
import os
import socket
import ssl
import subprocess
import tempfile
import unittest
from collections import Counter
from pathlib import Path
from unittest.mock import patch

import aiohttp
from aiohttp import web
from aiohttp.abc import AbstractResolver
from aiohttp.test_utils import TestClient, TestServer
from backend.server import create_app
from backend.providers import Provider
from backend.task_notices import TaskPublisher

AUTH = {"Authorization": "Bearer " + "x"*32}
TOPIC = "/" + "q"*32
TOKEN = "fixture-only-placeholder-token"
HOST = "notice.fixture.invalid"


class LoopbackResolver(AbstractResolver):
    def __init__(self, port):
        self.port = port

    async def resolve(self, host, port=0, family=socket.AF_INET):
        if host != HOST:
            raise OSError("unexpected external host")
        return [{"hostname": host, "host": "127.0.0.1", "port": self.port,
                 "family": socket.AF_INET, "proto": 0, "flags": 0}]

    async def close(self):
        pass


async def serve(app, context=None):
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    await web.TCPSite(runner, "127.0.0.1", 0, ssl_context=context).start()
    return runner, runner.addresses[0][1]


def fixture_tls(root: Path):
    """Generate a fresh loopback-only certificate, compatible with LibreSSL."""
    key, cert, config = root/"key.pem", root/"cert.pem", root/"openssl.cnf"
    config.write_text(f"[req]\nprompt = no\ndistinguished_name = dn\nx509_extensions = ext\n[dn]\nCN = {HOST}\n[ext]\nsubjectAltName = DNS:{HOST}\n")
    subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1",
                    "-keyout", str(key), "-out", str(cert), "-config",str(config)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    server_tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server_tls.load_cert_chain(cert,key)
    return server_tls, ssl.create_default_context(cafile=str(cert))


class Integration(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        server_tls, client_tls = await asyncio.to_thread(fixture_tls, root)
        self.calls = Counter()
        self.notices = []
        self.redirects = []
        self.status = 200
        sink = web.Application()

        async def notify(request):
            self.notices.append((request.headers.get("Authorization"), await request.text()))
            if self.status == 302:
                return web.Response(status=302, headers={"Location":f"https://{HOST}/redirect"})
            return web.Response(status=self.status)

        async def redirect(request):
            self.redirects.append(request.headers.get("Authorization"))
            return web.Response()

        sink.router.add_post(TOPIC, notify)
        sink.router.add_route("*", "/redirect", redirect)
        sink_runner, port = await serve(sink, server_tls)
        self.addAsyncCleanup(sink_runner.cleanup)
        upstream = web.Application()

        async def response(request):
            payload = await request.json()
            prompt = payload["messages"][-1]["content"]
            self.calls[prompt] += 1
            first = json.dumps({"message":{"content":"partial "},"done":False})+"\n"
            last = json.dumps({"message":{"content":"complete"},"done":True})+"\n"
            return web.Response(text=first if prompt=="break-stream" else first+last,
                                content_type="application/x-ndjson")
        upstream.router.add_post("/chat", response)
        upstream_runner, upstream_port = await serve(upstream)
        self.addAsyncCleanup(upstream_runner.cleanup)
        provider = Provider("ollama","","fixture")
        provider.base = f"http://127.0.0.1:{upstream_port}"
        provider.verified = True
        self.publisher = TaskPublisher({"COLAB_NTFY_ENABLED":"1","COLAB_NTFY_URL":f"https://{HOST}{TOPIC}",
                                        "COLAB_NTFY_TOKEN":TOKEN})

        async def probe():
            return {}

        # Only DNS and the upstream model are fixtures. The API, publisher,
        # HTTP/TLS connections, stream parser and notification queues are real.
        def local_client():
            return aiohttp.ClientSession(connector=aiohttp.TCPConnector(
                resolver=LoopbackResolver(port), ssl=client_tls))
        with patch("backend.server.TaskPublisher", return_value=self.publisher), patch("backend.server.ClientSession", side_effect=local_client), patch("backend.server.configured", return_value=None):
            app = create_app("lab","x"*32,probe=probe,providers={"ollama":provider})
            self.client = TestClient(TestServer(app))
            await self.client.start_server()
        self.addAsyncCleanup(self.client.close)
        async with self.client.get("/v1/sessions",headers=AUTH) as r:
            self.assertEqual(r.status,200)
            self.epoch = (await r.json())["epoch"]

    async def start(self,prompt):
        key = "chat-"+"a"*32
        data = dict(epoch=self.epoch,provider="ollama",model="fixture",messages=[dict(role="user",content=prompt)])
        for _ in range(2):
            async with self.client.post(f"/v1/chat/{key}/start",json=data,headers=AUTH) as r:
                self.assertEqual(r.status,200)
        for _ in range(100):
            async with self.client.get(f"/v1/{key}/events",headers=AUTH) as r:
                self.assertEqual(r.status,200)
                state=(await r.json())["events"][-1]["state"]
            if state["status"]!="streaming":
                await asyncio.wait_for(self.publisher.queue.join(),3)
                return state
            await asyncio.sleep(.025)
        self.fail("chat did not reach terminal state")

    async def test_actual_loopback_tls_encrypted_generic_notice_once(self):
        state = await self.start("private-prompt-fixture")
        self.assertEqual(state,{"status":"done","text":"partial complete"})
        self.assertEqual(self.calls["private-prompt-fixture"],1)
        self.assertEqual(self.notices,[("Bearer "+TOKEN,"A Colab Super task completed.")])
        self.assertEqual((self.publisher.delivered,self.publisher.failed),(1,0))
        print("HTTP stream completed, replayed POST generated once, one TLS notice, generic payload")

    async def test_truncated_upstream_and_rejected_ntfy_do_not_report_false_delivery(self):
        self.status=401
        state=await self.start("break-stream")
        self.assertEqual(state,{"status":"failed","text":"partial "})
        self.assertEqual(self.notices,[("Bearer "+TOKEN,"A Colab Super task failed.")])
        self.assertEqual((self.publisher.delivered,self.publisher.failed),(0,1))
        print("Truncated upstream => failed with partial; TLS endpoint 401 counted, no false delivery")

    async def test_tls_redirect_does_not_forward_credentials_or_break_chat(self):
        self.status=302
        state=await self.start("redirect-sink")
        self.assertEqual(state["status"],"done")
        self.assertEqual(len(self.notices),1)
        self.assertEqual(self.redirects,[])
        self.assertEqual((self.publisher.delivered,self.publisher.failed),(0,1))
        print("TLS 302 not followed; completion remains independent of notification failure")

    async def test_failed_notification_is_visible_to_authenticated_diagnostics(self):
        self.status=401
        await self.start("notice-rejected")
        self.assertEqual(self.publisher.failed,1)
        async with self.client.get("/v1/sessions",headers=AUTH) as r:
            body=await r.json()
        # An explicitly enabled integration must not silently lose delivery.
        state=body.get("notices")
        self.assertIsNotNone(state, "publisher failed=1 but authenticated inventory contains no notification status or error")
        self.assertGreaterEqual(state.get("failed",0),1)
        self.assertEqual(state["state"], "delivery_failed")
        self.assertEqual(state["lastError"], "auth")
        # Device snapshots carry diagnostics even without a new GPU revision.
        async with self.client.get("/v1/ollama/events", headers=AUTH,
                                   params={"epoch": self.epoch,"lastEventId":"1"}) as r:
            data = await r.json()
            self.assertEqual(r.status,200)
            self.assertEqual(data["notices"],state)
        self.assertNotIn(TOKEN,json.dumps(body))
        self.assertNotIn(TOPIC,json.dumps(body))
        self.assertNotIn(HOST,json.dumps(body))
        async with self.client.get("/v1/sessions") as r:
            self.assertEqual(r.status,401)
            self.assertNotIn("notices",await r.text())


class InvalidConfiguration(unittest.IsolatedAsyncioTestCase):
    async def test_explicit_invalid_ntfy_config_is_not_silent(self):
        async def probe(): return {}
        invalid={"COLAB_NTFY_ENABLED":"1","COLAB_NTFY_URL":"https://notice.fixture.invalid/short",
                 "COLAB_NTFY_TOKEN":TOKEN}
        with patch.dict(os.environ,invalid,clear=True):
            app=create_app("lab","x"*32,probe=probe,providers={})
        async with TestClient(TestServer(app)) as client:
            async with client.get("/v1/sessions",headers=AUTH) as r:
                inventory=await r.json()
                self.assertEqual(r.status,200)
            self.assertIn("notices",inventory,
                          "enabled but invalid topic: app starts healthy and inventory reports no configuration error")
            self.assertEqual(inventory["notices"]["state"],"invalid_config")
            self.assertEqual(inventory["notices"]["lastError"],"invalid_config")
            self.assertTrue(inventory["probeOk"])
            self.assertNotIn(TOKEN,json.dumps(inventory))


if __name__=="__main__":
    unittest.main(verbosity=2)

import asyncio
import json
import os
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from aiohttp import web
from aiohttp.resolver import ThreadedResolver
from backend.remote_reader import RemoteReader, PublicResolver, allowed, article, worker
from backend.browser_use_worker import extract, EXTRACT


class Reader(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.pool = SimpleNamespace(epoch="e")
        self.reader = RemoteReader(self.pool)
        self.d = dict(profile="browser-chat", epoch="e", action="read", step="a"*32,
                      url="https://news.example/a")
        self.enterContext(patch.dict(os.environ, COLAB_BROWSER_USE_PYTHON=sys.executable,
                                    COLAB_BROWSER_USE_CHROME=sys.executable,
                                    COLAB_BROWSER_USE_HOSTS="news.example"))
        self.fetch = self.enterContext(patch("backend.remote_reader.fetch", AsyncMock(return_value="html")))
        self.worker = self.enterContext(patch("backend.remote_reader.worker", AsyncMock(
            return_value=dict(excerpt="hello", links=[["/b","B"],["/b","duplicate"],
                ["/login","private"],["https://outside.example/a","external"]]))))

    async def test_read(self):
        result = await self.reader.call(self.d)
        self.assertEqual(result["article"], dict(excerpt="hello", links=[["https://news.example/b","B"]]))
        self.assertEqual(result["step"], self.d["step"])
        self.assertFalse(self.reader.running)

    async def test_disabled(self):
        with patch.dict(os.environ, COLAB_BROWSER_USE_PYTHON=""), self.assertRaises(web.HTTPServiceUnavailable):
            await self.reader.call(self.d)
        self.fetch.assert_not_awaited()

    async def test_scope(self):
        for change in [dict(epoch="old"),dict(profile="isolated"),dict(script="x"),
                       dict(url="https://other.example/"),dict(action="click")]:
            with self.assertRaises(web.HTTPException):
                await self.reader.call(self.d | change)
        self.fetch.assert_not_awaited()

    async def test_mixed_dns(self):
        resolver = PublicResolver()
        for ip in ["127.0.0.1","::1","169.254.169.254","10.2.3.4","::ffff:127.0.0.1"]:
            with patch.object(ThreadedResolver, "resolve", AsyncMock(return_value=[
                    {"host":"8.8.8.8"},{"host":ip}])), self.assertRaises(web.HTTPForbidden):
                await resolver.resolve("news.example",443)
        await resolver.close()

    async def test_stop_and_concurrent(self):
        event = asyncio.Event()
        async def block(url):
            event.set()
            await asyncio.Event().wait()
        self.fetch.side_effect = block
        pending = asyncio.create_task(self.reader.call(self.d))
        await asyncio.wait_for(event.wait(), 1)
        with self.assertRaises(web.HTTPTooManyRequests):
            await self.reader.call(self.d)
        await self.reader.call({k:v for k,v in self.d.items() if k!="url"} | dict(action="stop"))
        with self.assertRaises(web.HTTPConflict):
            await pending
        self.assertFalse(self.reader.running)
        self.worker.assert_not_awaited()

    async def test_epoch(self):
        async def rotate(url):
            self.pool.epoch = "other"
            return "html"
        self.fetch.side_effect = rotate
        with self.assertRaises(web.HTTPConflict):
            await self.reader.call(self.d)
        self.worker.assert_not_awaited()

    async def test_browser_cleanup(self):
        for failed in (True, False):
            browser = AsyncMock()
            page = browser.new_page.return_value
            page.evaluate.return_value = json.dumps(dict(excerpt="text",links=[]))
            if failed:
                page.evaluate.side_effect = ValueError()
                with self.assertRaises(ValueError):
                    await extract(browser, "<script>ignored</script>")
            else:
                self.assertEqual((await extract(browser, "<script>ignored</script>"))["excerpt"], "text")
            page.evaluate.assert_awaited_once_with(EXTRACT,"<script>ignored</script>")
            browser.kill.assert_awaited_once()

    def test_urls(self):
        for path in ["/admin","/a?b=1","/../a","/a#fragment","/x%20y","/reset"]:
            self.assertFalse(allowed("https://news.example"+path, {"news.example"}))

    def test_bounded(self):
        with self.assertRaises(web.HTTPBadGateway):
            article(self.d["url"],dict(excerpt="x"*4001,links=[]))
        links = [[f"/p{i}","a"] for i in range(40)]
        self.assertEqual(len(article(self.d["url"],dict(excerpt="t",links=links))["links"]),10)

    async def test_worker_has_private_temporary_directory_and_no_parent_secrets(self):
        from pathlib import Path
        proc = AsyncMock()
        proc.returncode = 0
        proc.pid = 123
        async def spawn(*args, **kwargs):
            env = kwargs["env"]
            self.assertEqual(env.get("TMPDIR"), kwargs["cwd"])
            self.assertNotIn("COLAB_TOKEN", env)
            self.assertNotIn("ALL_PROXY", env)
            self.assertIn("-I", args)
            self.assertTrue(kwargs["start_new_session"])
            (Path(kwargs["cwd"]) / "result.json").write_text('{"excerpt":"text","links":[]}')
            return proc
        with patch.dict(os.environ, COLAB_TOKEN="fixture"), patch(
            "backend.remote_reader.asyncio.create_subprocess_exec", side_effect=spawn
        ), patch("backend.remote_reader.os.killpg"):
            result = await worker("/python", "/chrome", "html")
        self.assertEqual(result["excerpt"], "text")
        proc.communicate.assert_awaited_once_with(b"html")

    async def test_interactive_requires_separate_host_consent(self):
        with patch.dict(os.environ, COLAB_BROWSER_USE_DYNAMIC_HOSTS=""), self.assertRaises(web.HTTPForbidden):
            await self.reader.call(dict(self.d, action="interactive", ocr=False))
        self.fetch.assert_not_awaited()

    async def test_interactive_bound_flags(self):
        with patch.dict(os.environ, COLAB_BROWSER_USE_DYNAMIC_HOSTS="news.example"):
            data = dict(self.d, action="interactive", ocr=True)
            response = await self.reader.call(data)
            self.assertEqual(response["article"]["excerpt"], "hello")
            self.assertEqual(self.worker.await_args.kwargs, dict(interactive=True, ocr=True))
            for bad in [dict(ocr=1), dict(script="x"), dict(clicks=5), dict(action="read")]:
                with self.assertRaises(web.HTTPBadRequest):
                    await self.reader.call(data | bad)

    async def test_reject_duplicate_stop_before_start(self):
        stop = {k:v for k,v in self.d.items() if k!="url"} | dict(action="stop")
        await self.reader.call(stop)
        await self.reader.call(stop)
        with self.assertRaises(web.HTTPConflict):
            await self.reader.call(self.d)
        self.fetch.assert_not_awaited()

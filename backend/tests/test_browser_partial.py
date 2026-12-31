"""Focused regression for partial live browser diagnostics (no Chromium/provider)."""
import os
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from aiohttp import web
from backend.advanced_browser import Broker, OriginPolicy, collect, MAX_REQUESTS, EXTRACT
from backend.remote_reader import RemoteReader

URL = "https://public.example/a"
COUNTS = dict(steps=3, requests=3, denied=0, capped=0, unavailable=0,
              action_failures=0, frame_failures=0, frames_omitted=0, content_truncated=0)


class PartialReader(unittest.IsolatedAsyncioTestCase):
    async def call(self, **counts):
        reader = RemoteReader(SimpleNamespace(epoch="e"))
        request = dict(epoch="e", step="b"*32, profile="browser-chat",
                       action="live", url=URL, vision=False)
        config = dict(COLAB_BROWSER_USE_LIVE_PYTHON=sys.executable,
                      COLAB_BROWSER_USE_CHROME=sys.executable,
                      COLAB_BROWSER_USE_HOSTS="public.example",
                      COLAB_BROWSER_USE_DYNAMIC_HOSTS="public.example",
                      COLAB_BROWSER_USE_LIVE_HOSTS="public.example")
        raw = dict(excerpt="Source text.", links=[], image=None) | COUNTS | counts
        with patch.dict(os.environ, config), patch(
                "backend.advanced_browser.worker", AsyncMock(return_value=raw)):
            return (await reader.call(request))["article"]

    async def test_complete_result(self):
        result = await self.call()
        self.assertFalse(result["partial"])
        self.assertEqual(result["reasons"], [])
        self.assertEqual(result["source_excerpt"], "Source text.")
        self.assertEqual(result["counts"], COUNTS)

    async def test_counts_and_reasons_are_separate_from_source(self):
        result = await self.call(steps=8, requests=64, denied=4, capped=2,
                                 unavailable=1, action_failures=1, frame_failures=2,
                                 frames_omitted=3, content_truncated=1)
        self.assertTrue(result["partial"])
        self.assertEqual(set(result["reasons"]), {
            "resource_denied", "resource_budget", "resource_unavailable",
            "step_budget", "action_failures", "frame_failures", "frames_omitted", "content_truncated"})
        self.assertEqual(result["excerpt"], "Source text.")
        self.assertEqual(result["source_excerpt"], "Source text.")
        self.assertEqual(result["counts"]["denied"], 4)

    async def test_reject_malformed_or_inconsistent_counters(self):
        for bad in ({"denied": True}, {"denied": -1}, {"requests": 65},
                    {"steps": 9}, {"frame_failures": "private url"},
                    {"action_failures": 1000001}, {"denied": 1, "capped": 2},
                    {"denied": 1, "capped": 1, "unavailable": 1}):
            with self.subTest(bad=bad), self.assertRaises(web.HTTPBadGateway):
                await self.call(**bad)

    async def test_budget_without_followup_denial_is_partial(self):
        result = await self.call(requests=MAX_REQUESTS)
        self.assertTrue(result["partial"])
        self.assertEqual(result["reasons"], ["resource_budget"])


class ResourceTracking(unittest.IsolatedAsyncioTestCase):
    async def test_denied_and_budget_are_distinct_and_never_fetch(self):
        broker = Broker(OriginPolicy(URL))
        broker.client = SimpleNamespace(get=AsyncMock())
        self.assertIsNone(await broker.fetch("http://169.254.169.254/latest", "GET", "xhr"))
        self.assertEqual((broker.denied, broker.capped, broker.unavailable), (1, 0, 0))
        broker.requests = MAX_REQUESTS
        self.assertIsNone(await broker.fetch(URL, "GET", "xhr"))
        self.assertEqual((broker.denied, broker.capped, broker.unavailable), (2, 1, 0))
        broker.client.get.assert_not_called()

    async def test_exhausted_retry_is_unavailable(self):
        class Response:
            status = 503
            async def __aenter__(self): return self
            async def __aexit__(self, *_): pass
        broker = Broker(OriginPolicy(URL))
        broker.client = SimpleNamespace(get=lambda *a, **k: Response())
        with patch("backend.advanced_browser.asyncio.sleep", AsyncMock()):
            self.assertIsNone(await broker.fetch(URL, "GET", "xhr"))
        self.assertEqual((broker.requests, broker.denied, broker.capped, broker.unavailable),
                         (2, 1, 0, 1))


class FrameTracking(unittest.IsolatedAsyncioTestCase):
    async def test_action_and_frame_errors_are_counted_with_other_text_preserved(self):
        class Broken:
            url = URL
            def locator(self, selector): raise RuntimeError("fixture action failure")
            async def evaluate(self, expression): raise RuntimeError("fixture frame failure")
        class Empty:
            def filter(self, **kwargs): return self
            async def count(self): return 0
        class Good:
            url = URL
            def locator(self, selector): return Empty()
            async def evaluate(self, expression):
                self.assert_extract = expression == EXTRACT
                return dict(excerpt="Public frame", links=[], truncated=True)
        frame = Good()
        page = SimpleNamespace(frames=[Broken(), frame,
                                      SimpleNamespace(url="https://else.example/a")],
                               evaluate=AsyncMock())
        with patch("backend.advanced_browser.settle", AsyncMock()):
            result = await collect(page, OriginPolicy(URL), False)
        self.assertEqual(result["excerpt"], "Public frame")
        self.assertGreater(result["action_failures"], 0)
        self.assertEqual(result["frame_failures"], 1)
        self.assertEqual(result["frames_omitted"], 1)
        self.assertTrue(frame.assert_extract)
        self.assertEqual(result["content_truncated"], 1)

"""Bounded production DOM settling; browser DOM is a synthetic fixture."""
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from backend.advanced_browser import OriginPolicy, collect, settle, MAX_SETTLE_SAMPLES, EXTRACT
from backend.remote_reader import live_diagnostics

URL = "https://public.example/a"
RESOURCE_COUNTS = dict(requests=1, denied=0, capped=0, unavailable=0)


class Empty:
    def filter(self, **kwargs): return self
    async def count(self): return 0


class Frame:
    url = URL
    def locator(self, selector): return Empty()
    async def evaluate(self, expression):
        assert expression == EXTRACT
        return dict(excerpt="Public text", links=[], truncated=False)


class Page:
    url = URL
    def __init__(self, mode):
        self.frames = [Frame()]
        self.samples = 0
        self.mode = mode

    async def evaluate(self, expression):
        if "scrollBy" in expression:
            return None
        self.samples += 1
        if self.mode == "changing":
            return [str(self.samples), 100 + self.samples]
        if self.mode == "empty":
            return ["", 0]
        if self.mode == "broken":
            raise RuntimeError("synthetic failure")
        if self.mode == "malformed":
            return [False, "not height"]
        return ["Stable source", 100]


class DomSettling(unittest.IsolatedAsyncioTestCase):
    async def test_settle_stable_and_unstable_sample_counts(self):
        with patch("backend.advanced_browser.asyncio.sleep", AsyncMock()):
            for mode, expected in (("stable",(True,3,False)),
                                   ("changing",(False,6,False)),
                                   ("empty",(False,6,False)),
                                   ("broken",(False,1,True)),
                                   ("malformed",(False,1,True))):
                with self.subTest(mode=mode):
                    page = Page(mode)
                    self.assertEqual(await settle(page), expected)
                    self.assertEqual(page.samples, expected[1])

    async def test_collect_stable_is_complete_and_changing_is_partial_at_cap(self):
        with patch("backend.advanced_browser.asyncio.sleep", AsyncMock()):
            for mode, samples, unsettled in (("stable",12,0),
                                              ("changing",MAX_SETTLE_SAMPLES,4),
                                              ("empty",MAX_SETTLE_SAMPLES,4)):
                with self.subTest(mode=mode):
                    page = Page(mode)
                    raw = await collect(page, OriginPolicy(URL), False)
                    self.assertEqual(page.samples, samples)
                    self.assertEqual(raw["dom_samples"], samples)
                    self.assertEqual(raw["dom_unsettled"], unsettled)
                    diag = live_diagnostics({**RESOURCE_COUNTS, **raw})
                    self.assertEqual(diag["partial"], bool(unsettled))
                    self.assertEqual(diag["reasons"], ["dom_unsettled"] if unsettled else [])
                    self.assertEqual(diag["counts"]["dom_samples"], samples)
                    self.assertEqual(raw["excerpt"], "Public text")

    async def test_sampler_failure_remains_action_failure_and_uncertain(self):
        with patch("backend.advanced_browser.asyncio.sleep", AsyncMock()):
            raw = await collect(Page("broken"), OriginPolicy(URL), False)
        self.assertEqual(raw["dom_unsettled"], 4)
        self.assertEqual(raw["dom_samples"], 4)
        self.assertEqual(raw["action_failures"], 4)
        self.assertEqual(live_diagnostics({**RESOURCE_COUNTS, **raw})["reasons"],
                         ["action_failures", "dom_unsettled"])

    def test_malformed_counters_rejected(self):
        for update in ({"dom_unsettled":5,"dom_samples":24},
                       {"dom_unsettled":4,"dom_samples":25},
                       {"dom_unsettled":False,"dom_samples":12},
                       {"dom_unsettled":0,"dom_samples":"private data"},
                       {"dom_samples":24}, {"dom_unsettled":1}):
            with self.subTest(update=update), self.assertRaises(ValueError):
                live_diagnostics(update)

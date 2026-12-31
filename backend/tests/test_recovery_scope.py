import sqlite3
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from aiohttp import web
from backend.github_recovery import recover
from backend.github_result import download
from backend.tests.test_release import FakeGitHub, archive


class RecoveryScope(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.item = dict(repo="lab/fixture", repoId="22", user=7, branch="main", sha="a"*40,
                         state="failed", request="b"*32, run=42, job=43, steps=[])
        self.ws = SimpleNamespace(
            delivery=SimpleNamespace(call=AsyncMock(return_value=self.item), check_head=AsyncMock()),
            pin=AsyncMock(), repo=self.item["repo"], session=SimpleNamespace(user=7, access="fixture"),
            review=SimpleNamespace(commit=self.item["sha"], branch="main"), entries={"fee.py"}, changes={})
        self.d = dict(request=self.item["request"], project="test", epoch="epoch", verb="diagnose")
        self.enterContext(patch("backend.factory_ci.fetch", AsyncMock(return_value="fee.py:1: error")))

    async def test_changed_head_after_log(self):
        self.ws.delivery.check_head.side_effect = [None, web.HTTPConflict()]
        with self.assertRaises(web.HTTPConflict):
            await recover(self.ws, self.d, None)

    async def test_replaced_job_after_log(self):
        self.ws.delivery.call.side_effect = [self.item, dict(self.item, job=99)]
        with self.assertRaises(web.HTTPConflict):
            await recover(self.ws, self.d, None)

    async def test_expired_session_after_log(self):
        self.ws.pin.side_effect = web.HTTPConflict()
        with self.assertRaises(web.HTTPConflict):
            await recover(self.ws, self.d, None)

    async def test_stable_diagnosis(self):
        result = await recover(self.ws, self.d, None)
        self.assertEqual(result["issues"], [dict(path="fee.py", line=1)])

    async def test_bad_metadata_before_archive(self):
        gh = FakeGitHub(self.item["sha"])
        for field, value in (("id", 0), ("id", -1), ("run", 42.0), ("count", True)):
            with self.subTest(field=field, value=value):
                listing = await gh.request(None, "/artifacts")
                entry = listing["artifacts"][0]
                if field == "run":
                    entry["workflow_run"]["id"] = value
                elif field == "count":
                    listing["total_count"] = value
                else:
                    entry[field] = value
                request = AsyncMock(side_effect=[listing, archive(self.item["sha"])])
                with patch.object(gh, "request", request), self.assertRaises(web.HTTPConflict):
                    await download(SimpleNamespace(gh=gh, cache=None), None, self.item, 0)
                self.assertEqual(request.await_count, 1)

    async def test_job_replaced_during_correction(self):
        self.ws.db = sqlite3.connect(":memory:")
        self.addCleanup(self.ws.db.close)
        self.ws.delivery.scope = "fixture"
        self.ws.call = AsyncMock(return_value=dict(source="if True\n    pass\n"))
        self.ws.delivery.call.side_effect = [self.item, dict(self.item, job=100)]
        with self.assertRaises(web.HTTPConflict):
            await recover(self.ws, dict(self.d, verb="correct", path="fee.py", line=1), None)

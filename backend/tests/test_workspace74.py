import unittest
from unittest.mock import AsyncMock, patch
from aiohttp import web
from backend.tests import test_release as release


class Workspace(unittest.IsolatedAsyncioTestCase):
    asyncSetUp = release.Delivery.asyncSetUp
    req = release.Delivery.req
    plan = release.Delivery.plan
    gh = release.Delivery.gh
    preview = release.Delivery.preview

    async def test_semantically_invalid_model_draft(self):
        key = "b" * 32
        with patch("backend.agent_tasks.propose", AsyncMock(return_value=("return 5", "fixture"))):
            await self.plan(path="new.py", key=key, instruction="repair")
            await self.a.running[key]
        self.assertEqual((await self.req("status", id=key))["status"], "failed")

    async def test_sibling_grant_after_detected_ref_change(self):
        a, b = await self.preview(), await self.preview()
        self.fake.head = "c" * 40
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Send", **a)
        self.fake.head = self.fake.base
        with self.assertRaises(web.HTTPForbidden):
            await self.gh("Send", **b)
        self.assertEqual(self.fake.commits, 0)

    async def test_device_not_configured(self):
        with self.assertRaises(web.HTTPServiceUnavailable):
            await self.gh("Device")

    async def batch(self):
        key = "b" * 32
        b = await self.plan(path="new.py", key=key)
        saved = await self.req("apply", id=key, approval=b["approval"])
        await self.gh("Link")
        ids = [self.key, key]
        receipts = [self.task["receipt"], saved["receipt"]]
        p = await self.gh("Preview", action="push", id=ids, receipt=receipts)
        self.assertIn("new.py", p["diff"])
        self.assertIn("a.py", p["diff"])
        return {k: p[k] for k in ("request", "push", "build")}, saved

    async def test_atomic_batch(self):
        g, _ = await self.batch()
        with patch.object(self.f.github, "request", AsyncMock(side_effect=self.fake.request)) as req:
            await self.gh("Send", **g)
            posts = [c.args[-1] for c in req.await_args_list if c.args[1] == "/graphql"]
            self.assertEqual(len(posts), 1)
            files = posts[0]["variables"]["input"]["fileChanges"]["additions"]
            self.assertEqual([f["path"] for f in files], ["a.py", "new.py"])
            self.assertEqual(self.fake.commits, 1)

    async def test_batch_rejects_partial_undo(self):
        g, b = await self.batch()
        await self.req("undo", id=b["id"], receipt=b["receipt"])
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Send", **g)
        self.assertEqual(self.fake.commits, 0)

    async def test_unique_logic_repair(self):
        result = await self.gh(
            "Logic",
            source="def eligible(x):\n    return x > 18\n",
            examples=[[17, False], [18, True], [19, True]],
        )
        self.assertIn(">= 18", result["source"])
        self.assertEqual(result["before"], 1)
        self.assertEqual(result["after"], 0)
        self.assertEqual(self.fake.commits, 0)

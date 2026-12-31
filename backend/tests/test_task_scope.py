import unittest
from unittest.mock import patch, AsyncMock
from aiohttp import web
from backend.tests import test_agent_tasks as suite


class Scope(unittest.IsolatedAsyncioTestCase):
    asyncSetUp = suite.Tasks.asyncSetUp
    req = suite.Tasks.req
    plan = suite.Tasks.plan

    async def test_no_retry_after_epoch_change(self):
        async def invalid(*args):
            self.a.jobs.pool.epoch = "new"
            return "if broken", "fixture"

        with patch("backend.agent_tasks.propose", AsyncMock(side_effect=invalid)) as model:
            await self.plan(instruction="fix")
            await self.a.running[self.key]
            self.assertEqual(model.await_count, 1)
            self.assertEqual(self.a.lookup(self.key)["error"], 409)

    async def test_epoch_changes_during_pin(self):
        async def change(*args):
            self.a.jobs.pool.epoch = "new"

        with patch.object(self.a.review, "inspect", change):
            with self.assertRaises(web.HTTPConflict):
                await self.req("list")

    async def test_change_during_source(self):
        original = self.a.source

        async def change(path):
            data = await original(path)
            self.a.jobs.pool.epoch += "a"
            return data

        t = await self.plan()
        applied = await self.req("apply", id=self.key, approval=t["approval"])
        with patch.object(self.a, "source", change), patch("backend.agent_tasks.export_file", return_value="copy") as export:
            for op in ("read", "export", "undo"):
                with self.subTest(op=op), self.assertRaises(web.HTTPConflict):
                    fields = dict(path="a.py") if op == "read" else dict(id=self.key, receipt=applied["receipt"])
                    await self.req(op, **fields)
            export.assert_not_called()
        self.assertEqual(self.a.lookup(self.key)["status"], "applied")

import asyncio
import unittest
from unittest.mock import patch, AsyncMock
from aiohttp import web
from backend.tests import test_agent_tasks as suite
from backend.factory import Factory
from backend.factory_ci import diagnoses


class Edge(unittest.IsolatedAsyncioTestCase):
    asyncSetUp = suite.Tasks.asyncSetUp
    req = suite.Tasks.req
    plan = suite.Tasks.plan

    async def test_cancel_wins_over_late_provider(self):
        started = asyncio.Event()

        async def late(*args):
            started.set()
            try:
                await asyncio.sleep(60)
            except asyncio.CancelledError:
                return "unexpected", "fixture"

        with patch("backend.agent_tasks.propose", late):
            await self.plan(instruction="edit")
            await started.wait()
            await self.req("cancel", id=self.key)
            self.assertEqual((await self.req("status", id=self.key))["status"], "cancelled")

    async def test_list_reconciles_expiration_after_restart(self):
        await self.plan()
        self.a.jobs.pool.epoch = "other"
        self.assertEqual((await self.req("list"))["tasks"][0]["status"], "expired")

    async def test_stale_approval_expires_during_source_read(self):
        t = await self.plan()
        clock = [t["expires"] - 1]
        original = self.a.source

        async def slow(path):
            clock[0] += 2
            return await original(path)

        with patch("backend.agent_tasks.time.time", lambda: clock[0]), patch.object(self.a, "source", slow):
            with self.assertRaises(web.HTTPConflict):
                await self.req("apply", id=self.key, approval=t["approval"])

    async def test_nontext_never_starts_model(self):
        read = await self.req("read", path="a.py")
        with self.assertRaises(web.HTTPBadRequest):
            await self.req(
                "plan", path="a.py", id=self.key, content=[], instruction="edit", base=read["base"]
            )

    async def test_file_cannot_be_parent(self):
        with self.assertRaises(web.HTTPForbidden):
            await self.plan("a.py/module.py")

    async def test_virtual_file_cannot_be_parent(self):
        t = await self.plan("new.py")
        await self.req("apply", id=t["id"], approval=t["approval"])
        with self.assertRaises(web.HTTPForbidden):
            await self.plan("new.py/module.py", "b" * 32)

    async def test_invalid_python_from_model_not_approvable(self):
        with patch("backend.agent_tasks.propose", AsyncMock(return_value=("if (", "fixture"))):
            await self.plan(instruction="edit")
            await self.a.running[self.key]
            self.assertEqual((await self.req("status", id=self.key))["status"], "failed")

    async def test_repair_replay_after_apply(self):
        f = Factory(self.a)
        f.repo = "org/test"
        args = dict(
            project="A",
            epoch=self.a.jobs.pool.epoch,
            op="suggest",
            job="1",
            repo=f.repo,
            path="a.py",
            line=1,
        )
        with patch("backend.factory.fetch", AsyncMock(return_value="a.py:1: error: unexpected")), patch(
            "backend.agent_tasks.propose", AsyncMock(return_value=("fixed", "fixture"))
        ) as model:
            result = await f.handle(args, None)
            await self.a.running[result["id"]]
            t = await self.req("status", id=result["id"])
            saved = await self.req("apply", id=t["id"], approval=t["approval"])
            self.assertEqual(await f.handle(args, None), saved)
            model.assert_awaited_once()

    def test_github_annotations(self):
        self.assertEqual(
            diagnoses("::error file=lib/main.dart,line=17,col=5::Unexpected token"),
            [dict(path="lib/main.dart", line=17)],
        )

    async def test_auto_retries_only_distinct_syntax_faults(self):
        from backend.factory_ci import fix_python

        source = "if a\n    pass\nif b\n    pass\n"
        self.assertEqual(fix_python(source, 1), "if a:\n    pass\nif b:\n    pass\n")
        with self.assertRaises(web.HTTPUnprocessableEntity):
            fix_python(source + "if c\n    pass\n", 1)

    async def test_model_can_repair_invalid_draft_without_auto_apply(self):
        with patch(
            "backend.agent_tasks.propose", AsyncMock(side_effect=[("if (", "fixture"), ("x=1", "fixture")])
        ) as model:
            await self.plan(instruction="correct")
            await self.a.running[self.key]
            result = await self.req("status", id=self.key)
            self.assertEqual(model.await_count, 2)
            self.assertIn("+x=1", result["diff"])
            self.assertEqual(result["status"], "pending")
            self.assertEqual((await self.a.source("a.py"))[0], "old")

    async def test_ci_receipt_and_limit_reservation_are_atomic(self):
        import sqlite3

        f = Factory(self.a)
        f.repo = "org/test"
        args = dict(
            project="A",
            epoch=self.a.jobs.pool.epoch,
            op="suggest",
            job="1",
            repo=f.repo,
            path="a.py",
            line=1,
        )
        self.a.db.execute(
            "CREATE TRIGGER reject_insert BEFORE INSERT ON repairs BEGIN SELECT RAISE(ABORT,'fixture'); END;"
        )
        with patch("backend.factory.fetch", AsyncMock(return_value="a.py:1: error: text")), patch(
            "backend.agent_tasks.propose", AsyncMock(return_value=("fixed", "fixture"))
        ) as model:
            with self.assertRaises((sqlite3.IntegrityError, web.HTTPServiceUnavailable)):
                await f.handle(args, None)
            await asyncio.sleep(0)
            self.assertEqual((await self.req("list"))["tasks"], [])
            model.assert_not_awaited()

    async def test_ci_read_only_never_fetches_to_repair(self):
        self.a.mode = "read"
        f = Factory(self.a)
        f.repo = "org/test"
        with patch("backend.factory.fetch", AsyncMock()) as fetch:
            with self.assertRaises(web.HTTPForbidden):
                await f.handle(
                    dict(project="A", epoch=self.a.jobs.pool.epoch, op="auto", job="2", repo=f.repo), None
                )
            fetch.assert_not_awaited()

    def test_flutter_analyzer_machine_diagnostics(self):
        self.assertEqual(
            diagnoses("ERROR|SYNTACTIC_ERROR|EXPECTED_TOKEN|lib/home.dart|13|2|1|Expected a token."),
            [dict(path="lib/home.dart", line=13)],
        )

import asyncio
import os
import sqlite3
import tempfile
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch, AsyncMock
from types import SimpleNamespace
from aiohttp import web
from backend.agent_review import ProjectReview
from backend.agent_tasks import AgentTasks
from backend.pool import Pool


class Tasks(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = root = Path(tmp.name).resolve()

        def git(*cmd):
            return subprocess.check_output(
                ["git", "-c", "user.name=test", "-c", "user.email=t@example.invalid", *cmd],
                cwd=root,
                text=True,
            ).strip()

        self.git = git
        git("init", "-qb", "main")
        (root / "a.py").write_text("old")
        (root / "link.py").symlink_to(root / "a.py")
        git("add", ".")
        git("commit", "-qm", "fixture")
        db = sqlite3.connect(root / "tasks.db")
        self.addCleanup(db.close)
        jobs = SimpleNamespace(pool=Pool("host"), db=db)
        with patch.dict(
            os.environ,
            COLAB_AGENT_ACCESS="write",
            COLAB_REVIEW_ROOT=str(root),
            COLAB_REVIEW_PROJECT="A",
            COLAB_REVIEW_BRANCH="main",
            COLAB_REVIEW_COMMIT=git("rev-parse", "HEAD"),
        ):
            self.a = AgentTasks(ProjectReview(), jobs)
        self.addAsyncCleanup(self.a.close)
        self.key = "a" * 32

    async def req(self, op, **kw):
        return await self.a.handle(dict(project="A", epoch=self.a.jobs.pool.epoch, op=op) | kw, None)

    async def plan(self, path="a.py", key=None, instruction=""):
        read = await self.req("read", path=path)
        return await self.req(
            "plan",
            path=path,
            id=key or self.key,
            base=read["base"],
            content="" if instruction else "new",
            instruction=instruction,
        )

    async def test_retry_and_restore(self):
        t = await self.plan()
        self.assertEqual(t, await self.plan())
        self.assertIn("-old", t["diff"])
        self.assertEqual((await self.req("read", path="a.py"))["source"], "old")

        async def apply():
            return await self.req("apply", id=self.key, approval=t["approval"])

        a, b = await asyncio.gather(apply(), apply())
        self.assertEqual(a, b)
        self.assertEqual(len(a["history"]), 2)
        self.assertEqual((await self.req("read", path="a.py"))["source"], "new")
        self.assertEqual((self.root / "a.py").read_text(), "old")
        self.a.jobs.pool.epoch = "restart"
        self.assertEqual(await self.req("status", id=self.key), a)
        await self.req("undo", id=self.key, receipt=a["receipt"])
        self.assertEqual((await self.req("read", path="a.py"))["source"], "old")

    async def test_permissions(self):
        for path in ["../a.py", "link.py", "credentials.py", ".git/hooks/x.py", "/tmp/x.py"]:
            with self.assertRaises(web.HTTPForbidden):
                await self.req("read", path=path)
        for kw in [dict(project="B"), dict(command="push")]:
            with self.assertRaises(web.HTTPForbidden):
                await self.req("list", **kw)
        self.a.mode = "read"
        with self.assertRaises(web.HTTPForbidden):
            await self.plan()

    async def test_cancel_and_scope(self):
        t = await self.plan("b.py")
        with self.assertRaises(web.HTTPForbidden):
            await self.req("apply", id=self.key, approval="wrong")
        await self.req("cancel", id=self.key)
        with self.assertRaises(web.HTTPConflict):
            await self.req("apply", id=self.key, approval=t["approval"])
        self.git("commit", "--allow-empty", "-qm", "moved")
        with self.assertRaises(web.HTTPConflict):
            await self.req("list")

    async def test_concurrent_create(self):
        t = await self.plan("b.py")
        other = await self.plan("b.py", "b" * 32)
        await self.req("apply", id=self.key, approval=t["approval"])
        with self.assertRaises(web.HTTPConflict):
            await self.req("apply", id=other["id"], approval=other["approval"])

    async def test_stop_planner(self):
        async def slow(*args):
            await asyncio.sleep(60)

        with patch("backend.agent_tasks.propose", slow):
            t = await self.plan(instruction="fix")
            self.assertEqual(t["status"], "planning")
            await self.req("cancel", id=self.key)
            self.assertEqual((await self.req("status", id=self.key))["status"], "cancelled")
            self.assertFalse(self.a.running)

    async def test_http_lost_apply_and_restart(self):
        from aiohttp.test_utils import TestClient, TestServer
        from aiohttp import ClientConnectionError
        from backend.server import create_app

        async def probe():
            return {}

        async def connect(drop):
            with patch.dict(
                os.environ,
                COLAB_AGENT_ACCESS="write",
                COLAB_REVIEW_ROOT=str(self.root),
                COLAB_REVIEW_PROJECT="A",
                COLAB_REVIEW_BRANCH="main",
                COLAB_REVIEW_COMMIT=self.git("rev-parse", "HEAD"),
            ):
                app = create_app("lab", "x" * 32, providers={}, probe=probe, database=self.root / "http.db")

            @web.middleware
            async def lost(request, handler):
                result = await handler(request)
                if drop and request.method == "POST" and (await request.json())["op"] == "apply":
                    request.transport.abort()
                return result

            app.middlewares.append(lost)
            client = TestClient(TestServer(app), headers={"Authorization": "Bearer " + "x" * 32})
            await client.start_server()
            self.addAsyncCleanup(client.close)
            epoch = (await (await client.get("/v1/sessions")).json())["epoch"]

            async def send(op, **args):
                r = await client.post("/v1/agent/task", json=dict(project="A", epoch=epoch, op=op, **args))
                self.assertEqual(r.status, 200)
                return await r.json()

            return client, send

        client, post = await connect(True)
        read = await post("read", path="a.py")
        t = await post("plan", path="a.py", base=read["base"], content="new", instruction="", id=self.key)
        with self.assertRaises(ClientConnectionError):
            await post("apply", id=self.key, approval=t["approval"])
        await client.close()
        _, post = await connect(False)
        saved = await post("status", id=self.key)
        self.assertEqual(saved["status"], "applied")
        self.assertEqual(await post("apply", id=self.key, approval=t["approval"]), saved)
        self.assertEqual((await post("read", path="a.py"))["revision"], 1)

    async def test_resource_route_and_isolation(self):
        from backend.agent_planner import propose, SYSTEM
        from backend.providers import Provider
        from backend.pool import parse_cards
        from backend.tests.test_chat import StreamClient

        p = Provider("ollama", "", "fixture")
        p.verified = True
        pool = self.a.jobs.pool
        pool.update(parse_cards("0, GPU-test, T4, 15360, 12000"))
        from backend.chat_jobs import ChatJobs

        jobs = ChatJobs(pool, {"ollama": p}, {"ollama": asyncio.Lock()}, False)
        self.addAsyncCleanup(jobs.close)
        client = StreamClient(['{"message":{"content":"new"},"done":true}'])
        self.assertEqual(await propose(jobs, client, "a.py", "old", "edit"), ("new", "fixture"))
        self.assertEqual(client.params["json"]["messages"][0]["content"], SYSTEM)
        self.assertFalse(pool.claims)
        ticket = pool.acquire([0])
        with self.assertRaises(web.HTTPServiceUnavailable):
            await propose(jobs, client, "a.py", "old", "edit")
        pool.release(ticket)

    async def test_export_requires_approved_revision(self):
        t = await self.plan()
        with tempfile.TemporaryDirectory() as output, patch.dict(
            os.environ, COLAB_AGENT_EXPORT_ROOT=str(Path(output).resolve())
        ):
            with self.assertRaises(web.HTTPForbidden):
                await self.req("export", id=self.key, receipt="wrong")
            done = await self.req("apply", id=self.key, approval=t["approval"])
            alias = self.root / "output-link"
            alias.symlink_to(Path(output).resolve(), target_is_directory=True)
            with patch.dict(os.environ, COLAB_AGENT_EXPORT_ROOT=str(alias)):
                with self.assertRaises(web.HTTPServiceUnavailable):
                    await self.req("export", id=self.key, receipt=done["receipt"])
                self.assertFalse(any(Path(output).iterdir()))
            saved = await self.req("export", id=self.key, receipt=done["receipt"])
            self.assertEqual((Path(output) / saved["output"]).read_text(), "new")
            self.assertEqual(await self.req("export", id=self.key, receipt=done["receipt"]), saved)
            self.assertEqual((self.root / "a.py").read_text(), "old")

    async def test_old_epoch_cannot_be_approved(self):
        t = await self.plan()
        self.a.jobs.pool.epoch = "restarted"
        self.assertEqual((await self.req("status", id=self.key))["status"], "expired")
        with self.assertRaises(web.HTTPConflict):
            await self.req("apply", id=self.key, approval=t["approval"])

    async def test_ci_retry_cap_and_duplicate_receipt(self):
        from backend.factory import Factory

        for n in range(3):
            (self.root / f"f{n}.py").write_text("if True\n    pass\n")
        self.git("add", "f0.py", "f1.py", "f2.py")
        self.git("commit", "-qm", "syntax faults")
        self.a.review.commit = self.git("rev-parse", "HEAD")
        f = Factory(self.a)
        f.repo = "org/test"
        log = "\n".join(f'File "f{n}.py", line 1' for n in range(3))

        async def repair(n):
            return await f.handle(
                dict(
                    project="A",
                    epoch=self.a.jobs.pool.epoch,
                    op="repair",
                    repo=f.repo,
                    job="1",
                    path=f"f{n}.py",
                    line=1,
                ),
                None,
            )

        with patch("backend.factory.fetch", AsyncMock(return_value=log)):
            t = await repair(0)
            self.assertEqual(t["status"], "pending")
            self.assertEqual(await repair(0), t)
            self.assertIn("+if True:", t["diff"])
            await repair(1)
            with self.assertRaises(web.HTTPTooManyRequests):
                await repair(2)

    async def test_ci_planner_uses_only_location_and_deduplicates(self):
        from backend.factory import Factory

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
        with patch("backend.factory.fetch", AsyncMock(return_value="a.py:1: error: DO_NOT_SEND")), patch(
            "backend.agent_tasks.propose", AsyncMock(return_value=("fixed", "fixture"))
        ) as model:
            result = await f.handle(args, None)
            await self.a.running[result["id"]]
            again = await f.handle(args, None)
            self.assertEqual(again["status"], "pending")
            self.assertEqual(again["id"], result["id"])
            self.assertNotIn("DO_NOT_SEND", model.await_args.args[-1])
            model.assert_awaited_once()

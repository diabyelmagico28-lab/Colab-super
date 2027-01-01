import asyncio
import json
import os
import secrets
import sqlite3
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer

from backend.app_plans import ApplicationPlans, validate_proposal, _SCHEMA
from backend.chat_stream import upstream
from backend.providers import Provider, ProviderError
from backend.contract import Contract
from backend.server import create_app
from backend.pool import Pool

PROPOSAL = dict(title="Offline task tracker",
                requirements=["Store tasks locally"],
                acceptance=["Restart after saving task => Saved task appears"], questions=[])


class PlanWire(unittest.TestCase):
    def test_structured_format_is_local_only_and_normal_chat_unchanged(self):
        messages = [{"role":"user","content":"idea"}]
        llama = Provider("llama","","fixture")
        llama.context = 3072
        _, constrained = upstream(llama,messages,schema=_SCHEMA)
        self.assertEqual(constrained["response_format"]["schema"], _SCHEMA)
        self.assertEqual(constrained["temperature"],0)
        _, normal = upstream(llama,messages)
        self.assertNotIn("response_format", normal)
        self.assertNotIn("temperature", normal)
        ollama = Provider("ollama","","fixture")
        _, data = upstream(ollama,messages,schema=_SCHEMA)
        self.assertEqual(data["format"], _SCHEMA)
        self.assertEqual(data["options"]["temperature"],0)
        _, normal = upstream(ollama,messages)
        self.assertNotIn("format", normal)
        for kind in ("gemini","openrouter"):
            cloud = Provider(kind,"","fixture")
            with self.assertRaises(ProviderError):
                upstream(cloud,messages,schema=_SCHEMA)


class AppPlans(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.agent = SimpleNamespace(db=self.db, scope="fixture-a", mode="write",
            review=SimpleNamespace(project="A", root="", branch="", commit=""),
            jobs=SimpleNamespace(pool=Pool("host")), pin=AsyncMock())
        self.planner = AsyncMock(return_value=(PROPOSAL, "local-fixture"))
        self.engine = ApplicationPlans(self.agent, planner=self.planner)
        self.addAsyncCleanup(self.engine.close)
        self.key = "a" * 32

    async def req(self, op, **extra):
        return await self.engine.handle({"op": op, "project": "A",
            "epoch": self.agent.jobs.pool.epoch, **extra}, None)

    async def create(self):
        result = await self.req("create", id=self.key, idea="a task app")
        self.assertEqual(result["status"], "planning")
        await asyncio.gather(*self.engine.running.values())
        return await self.req("status", id=self.key)

    async def test_review_requires_explicit_approval_and_graph_cannot_execute(self):
        p = await self.create()
        self.assertEqual(p["status"], "review")
        self.assertFalse(p["externalApproval"])
        self.assertFalse(p["executionEnabled"])
        self.assertTrue(all(row["status"] == "pending" for row in p["steps"]))
        with self.assertRaises(web.HTTPConflict):
            await self.req("approve", id=self.key, revision=p["revision"], approval="f" * 64)
        approved = await self.req("approve", id=self.key, revision=p["revision"], approval=p["approval"])
        self.assertEqual(approved["status"], "approved")
        self.assertEqual([s["status"] for s in approved["steps"]],
                         ["accepted", "ready"] + ["pending"] * 5)
        self.assertFalse(approved["externalApproval"])
        self.assertEqual(approved["reason"], "execution_not_enabled")
        with self.assertRaises(web.HTTPBadRequest):
            await self.req("execute", id=self.key)
        paused = await self.req("pause", id=self.key, revision=approved["revision"])
        resumed = await self.req("resume", id=self.key, revision=paused["revision"])
        cancelled = await self.req("cancel", id=self.key, revision=resumed["revision"])
        self.assertEqual(cancelled["status"], "cancelled")
        self.assertTrue(all(s["status"] == "pending" for s in cancelled["steps"]))
        with self.assertRaises(web.HTTPConflict):
            await self.req("resume", id=self.key, revision=cancelled["revision"])

    async def test_duplicate_request_no_second_model_call_and_stale_revision_rejected(self):
        p = await self.create()
        self.assertEqual(await self.req("create", id=self.key, idea="a task app"), p)
        self.assertEqual(self.planner.await_count, 1)
        with self.assertRaises(web.HTTPConflict):
            await self.req("create", id=self.key, idea="different")
        with self.assertRaises(web.HTTPConflict):
            await self.req("cancel", id=self.key, revision=p["revision"] - 1)

    async def test_clarification_then_review(self):
        self.planner.side_effect = [(dict(PROPOSAL, questions=["Offline only?"]), "fixture"),
                                    (PROPOSAL, "fixture")]
        p = await self.create()
        self.assertEqual(p["status"], "needs_clarification")
        self.assertIsNone(p["approval"])
        new = await self.req("revise", id=self.key, revision=p["revision"], answer="Offline only")
        self.assertEqual(new["status"], "planning")
        await asyncio.gather(*self.engine.running.values())
        p = await self.req("status", id=self.key)
        self.assertEqual(p["status"], "review")
        self.assertEqual(p["answers"], ["Offline only"])

    async def test_no_cross_project_or_epoch_or_read_only_access(self):
        await self.create()
        with self.assertRaises(web.HTTPForbidden):
            await self.req("list", project="B")
        with self.assertRaises(web.HTTPConflict):
            await self.req("list", epoch="old")
        self.agent.mode = "read"
        with self.assertRaises(web.HTTPForbidden):
            await self.req("list")
        self.agent.mode = "write"
        self.agent.scope = "fixture-b"
        self.assertEqual((await self.req("list"))["plans"], [])
        with self.assertRaises(web.HTTPNotFound):
            await self.req("status", id=self.key)

    async def test_restart_expires_review_and_does_not_resubmit(self):
        p = await self.create()
        self.agent.jobs.pool.epoch = "other"
        current = await self.req("status", id=self.key)
        self.assertEqual(current["status"], "review_required")
        self.assertIsNone(current["approval"])
        with self.assertRaises(web.HTTPConflict):
            await self.req("approve", id=self.key, revision=p["revision"], approval=p["approval"])
        updated = await self.req("review", id=self.key, revision=current["revision"])
        self.assertNotEqual(updated["approval"], p["approval"])
        self.assertEqual(self.planner.await_count, 1)

    async def test_cancel_while_model_is_running_no_late_resurrection(self):
        started = asyncio.Event()
        async def slow(*args):
            started.set()
            try:
                await asyncio.sleep(60)
            except asyncio.CancelledError:
                # Simulate a provider that returns even after cancellation.
                return PROPOSAL, "fixture"
        self.engine.planner = slow
        p = await self.req("create", id=self.key, idea="a task app")
        await started.wait()
        await self.req("cancel", id=self.key, revision=p["revision"])
        if self.engine.running:
            await asyncio.gather(*self.engine.running.values(), return_exceptions=True)
        self.assertEqual((await self.req("status", id=self.key))["status"], "cancelled")

    async def test_deadline_model_or_bad_response_explicit_failure(self):
        self.planner.side_effect = web.HTTPServiceUnavailable()
        p = await self.create()
        self.assertEqual(p["status"], "failed")
        self.assertEqual(p["reason"], "model_unavailable")
        self.planner.side_effect = None
        self.planner.return_value = (dict(PROPOSAL, tool="publish"), "fixture")
        await self.req("revise", id=self.key, revision=p["revision"], answer="try again")
        await asyncio.gather(*self.engine.running.values())
        p = await self.req("status", id=self.key)
        self.assertEqual((p["status"], p["reason"]), ("failed","invalid_proposal"))

    async def test_input_secrets_and_model_action_injection_rejected(self):
        for text in ("Authorization: Bearer " + "fixture" * 5,
                     "cookie=fixture", "x" * 3201):
            with self.assertRaises(web.HTTPBadRequest):
                await self.req("create", id=self.key, idea=text)
        for payload in (dict(PROPOSAL, action="run"), dict(PROPOSAL, acceptance=[]), dict(PROPOSAL, acceptance=["1"]),
                        dict(PROPOSAL, acceptance=["same","SAME"])):
            with self.assertRaises(web.HTTPUnprocessableEntity):
                validate_proposal(json.dumps(payload))
        with self.assertRaises(web.HTTPUnprocessableEntity):
            validate_proposal('{"title":"a","title":"b"}')


class LiveLocalAPI(unittest.IsolatedAsyncioTestCase):
    async def test_actual_authenticated_http_sqlite_and_unavailable_model(self):
        # Real loopback HTTP, real middleware and SQLite; no remote model.
        token = secrets.token_urlsafe(32)
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {
            "COLAB_AGENT_ACCESS": "write", "COLAB_REVIEW_PROJECT": "A",
            "COLAB_REVIEW_ROOT": "", "COLAB_REVIEW_BRANCH": "", "COLAB_REVIEW_COMMIT": "",
        }):
            for process in range(2):
                app = create_app("fixture", token, probe=AsyncMock(return_value={}),
                                 providers={}, strict=True, database=tmp+"/state.sqlite")
                async with TestClient(TestServer(app)) as http:
                    path = "/v1/agent/application-plan"
                    hello = await http.get("/v1/hello", params={"api":"2", "nonce":secrets.token_hex(16)})
                    epoch = (await hello.json())["epoch"]
                    auth = {"Authorization": Contract("fixture", token, epoch).bearer.decode()}
                    data = dict(project="A", epoch=epoch, op="status", id="b"*32)
                    unauthenticated = await http.post(path, json=data)
                    self.assertEqual(unauthenticated.status, 401)
                    if process == 0:
                        created = await http.post(path, json=dict(data, op="create", idea="an offline calculator"), headers=auth)
                        self.assertEqual(created.status, 200)
                        self.assertEqual((await created.json())["status"], "planning")
                        for _ in range(30):
                            result = await http.post(path, json=data, headers=auth)
                            p = await result.json()
                            if p["status"] != "planning":
                                break
                            await asyncio.sleep(.01)
                    else:
                        result = await http.post(path, json=data, headers=auth)
                        self.assertEqual(result.status, 200)
                        p = await result.json()
                    self.assertEqual((p["status"], p["reason"]), ("failed", "model_unavailable"))
                    self.assertFalse(p["executionEnabled"])
                    self.assertIsNone(p["approval"])
                    other = await http.post(path, json=dict(data, project="B"), headers=auth)
                    self.assertEqual(other.status, 403)

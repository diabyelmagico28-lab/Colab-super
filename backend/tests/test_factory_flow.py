"""Independent flow regressions: real SQLite/services, synthetic model and GitHub."""
import asyncio
import base64
import json
import sqlite3
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock
from aiohttp import web
from backend.app_plans import ApplicationPlans
from backend.pool import Pool
from backend.project_builder import ProjectBuilder, _source
from backend.project_verifier import ProjectVerifier
from backend.factory_build import FactoryBuild, JOBS, ARTIFACTS
from backend.factory_flow import FactoryFlow
from backend.tests.test_factory_build import MockTransport, make_archive, IDENTITY, COMMIT
from backend.tests.test_project_builder import APP,TEST,PLAN
from backend.tests.test_project_verifier import INDEPENDENT
from backend.github_workspace import blob

class DynamicGitHub(MockTransport):
    def __init__(self,session):
        super().__init__(session);self.blobs={};self.runs=0;self.fail_first=False;self.environment_failure=False;self.analyzer_failure=False;self.hold=False
    async def request(self,client,path,method="GET",body=None,archive=False):
        if path=="/git/blobs":
            raw=base64.b64decode(body["content"]);self.blobs[blob(raw)]=raw
        if path=="/git/trees":
            m=next(x["sha"] for x in body["tree"] if x["path"]=="factory-project/source-manifest.json")
            self.manifest=json.loads(self.blobs[m])
        if path=="/git/refs":
            self.runs+=1
            self.run="failure" if self.fail_first and self.runs==1 else "success"
        if path.startswith("/actions/runs?"):
            self.calls.append((method,path,body))
            from urllib.parse import parse_qs,urlsplit
            q=parse_qs(urlsplit(path).query)
            return dict(workflow_runs=[dict(id=7,head_sha=COMMIT,head_branch=q["branch"][0],path=".github/workflows/factory-build.yml",
                repository=dict(id=12),event="push",run_attempt=1,status="in_progress" if self.hold else "completed",conclusion=None if self.hold else self.run)])
        if path=="/actions/runs/7/jobs?per_page=50" and self.run=="failure":
            name="Setup pinned Flutter" if self.environment_failure else ("Analyze generated application" if self.analyzer_failure else "Run independent acceptance tests")
            return dict(total_count=3,jobs=[dict(name=k,head_sha=COMMIT,conclusion="failure" if k=="verify" else "skipped",
                steps=[dict(name=n,conclusion="failure" if n==name and k=="verify" else "success") for n in sorted(v)]) for k,v in JOBS.items()])
        return await super().request(client,path,method,body,archive)

class FactoryFlowTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.db=sqlite3.connect(":memory:");self.addCleanup(self.db.close)
        agent=SimpleNamespace(db=self.db,scope="fixture",mode="write",
            review=SimpleNamespace(project="P",root="",branch="",commit=""),
            jobs=SimpleNamespace(pool=Pool("host")),pin=AsyncMock())
        self.plans=ApplicationPlans(agent,planner=AsyncMock(return_value=(PLAN,"fixture")))
        self.builder=ProjectBuilder(self.plans,generator=AsyncMock(side_effect=[(APP,"fixture"),(TEST,"fixture")]))
        self.verifier=ProjectVerifier(self.builder,generator=AsyncMock(return_value=(INDEPENDENT,"fixture")))
        session=SimpleNamespace(workspace=SimpleNamespace(key="ws",repo="owner/factory-lab",tokens={"contents":"fixture"}),access="fixture",revoking=False)
        accounts=SimpleNamespace(prune=lambda:None,sessions={"session":session})
        self.transport=DynamicGitHub(session)
        self.build=FactoryBuild(self.verifier,accounts,transport=lambda _:self.transport)
        self.proposal=AsyncMock(return_value=APP.replace("'Counter'","'Counter fixed'"))
        self.flow=FactoryFlow(self.verifier,self.build,repair=self.proposal,poll=.001,delivery_poll=.001)
        for s in (self.plans,self.builder,self.verifier,self.build,self.flow):self.addAsyncCleanup(s.close)
        self.agent=agent;self.key="f"*32;self.plan="a"*32
        await self.call(self.plans,"create",id=self.plan,idea="counter")
        await asyncio.gather(*self.plans.running.values())
        p=await self.call(self.plans,"status",id=self.plan)
        self.approved=await self.call(self.plans,"approve",id=self.plan,revision=p["revision"],approval=p["approval"])
    async def call(self,s,op,**d):
        return await s.handle(dict(op=op,project="P",epoch=self.agent.jobs.pool.epoch,**d),None)
    async def wait(self,*states):
        async with asyncio.timeout(4):
            while True:
                j=self.flow.lookup(self.key)
                if j["status"] in states:return self.flow.public(j)
                if j["status"] in {"blocked","paused","complete"}:self.fail(str(j["status"])+":"+str(j["reason"]))
                await asyncio.sleep(.003)
    async def start(self):
        r=await self.call(self.flow,"start",id=self.key,plan=self.plan,planRevision=self.approved["revision"],name="fixture_app",workspace="ws")
        self.assertFalse(r["published"]);return await self.wait("awaiting_publish")
    async def approve(self,r,max_repairs=2):
        return await self.call(self.flow,"approve",id=self.key,revision=r["revision"],approval=r["approval"],public=True,build=True,maxRepairs=max_repairs)
    async def test_whole_flow_requires_approval_and_verifies_both(self):
        r=await self.start();self.assertEqual(self.transport.runs,0)
        with self.assertRaises(web.HTTPConflict):
            await self.call(self.flow,"approve",id=self.key,revision=r["revision"],approval=r["approval"],public=False,build=True,maxRepairs=2)
        await self.approve(r)
        finished=await self.wait("complete")
        self.assertTrue(finished["built"]);self.assertTrue(finished["verified"])
        self.assertEqual(self.transport.runs,1);self.proposal.assert_not_awaited()
        again=await self.call(self.flow,"status",id=self.key)
        self.assertEqual(again["delivery"]["run"],7)
        chunk=await self.call(self.flow,"artifact",id=self.key,kind="ipa",offset=0)
        self.assertTrue(chunk["chunk"])
        self.assertEqual(self.transport.runs,1)
    async def test_automatic_repair_preserves_both_tests(self):
        self.transport.fail_first=True
        p=await self.start();v0=self.verifier._lookup(p["verificationId"])
        b0=self.builder._lookup(p["builderId"])
        await self.approve(p,1)
        q=await self.wait("complete")
        self.assertEqual(q["attempt"],1);self.assertEqual(self.transport.runs,2)
        v1=self.verifier._lookup(q["verificationId"]);b1=self.builder._lookup(q["builderId"])
        self.assertEqual(v0["independentSha"],v1["independentSha"])
        self.assertEqual(b0["files"]["test/app_test.dart"],b1["files"]["test/app_test.dart"])
        self.assertNotEqual(b0["sha256"],b1["sha256"])
        self.assertEqual(self.proposal.await_args.args[4],{"failedStage":"independent"})
        self.assertNotIn(INDEPENDENT,str(self.proposal.await_args))
        self.assertEqual(self.builder._lookup(p["builderId"])["sha256"],b0["sha256"])
    async def test_trusted_compiler_adapter_precedes_model_after_analysis_failure(self):
        from backend.tests.test_factory_compiler_fix import OLD,NEW
        self.builder.generator=AsyncMock(side_effect=[(OLD,"fixture"),(TEST,"fixture")])
        self.transport.fail_first=True;self.transport.analyzer_failure=True
        self.flow.compiler_fix=AsyncMock(return_value=NEW)
        await self.approve(await self.start(),1)
        q=await self.wait("complete")
        self.assertTrue(q["verified"])
        self.flow.compiler_fix.assert_awaited_once()
        self.proposal.assert_not_awaited()
        self.assertEqual(q["history"][0]["repairMethod"],"compiler")

    async def test_environment_failure_does_not_ask_model_to_repair(self):
        self.transport.fail_first=True;self.transport.environment_failure=True
        await self.approve(await self.start(),3)
        q=await self.wait("blocked");self.assertFalse(q["built"]);self.assertEqual(self.transport.runs,1)
        self.proposal.assert_not_awaited()
    async def test_zero_repair_permission_stops_after_real_failure(self):
        self.transport.fail_first=True
        await self.approve(await self.start(),0)
        q=await self.wait("blocked");self.assertFalse(q["verified"]);self.assertEqual(self.transport.runs,1)
        self.proposal.assert_not_awaited()
    async def test_repeated_source_repair_is_blocked(self):
        self.transport.fail_first=True;self.proposal.return_value=APP
        await self.approve(await self.start(),3)
        q=await self.wait("blocked");self.assertFalse(q["built"]);self.assertEqual(self.transport.runs,1)
        self.assertEqual(q["reason"],"unsafe_or_unchanged_repair")
    async def test_wrong_scope_and_client_forged_receipt_refused(self):
        await self.start()
        with self.assertRaises(web.HTTPBadRequest):
            await self.call(self.flow,"status",id=self.key,built=True)
        with self.assertRaises(web.HTTPConflict):
            await self.call(self.flow,"start",id=self.key,plan=self.plan,planRevision=self.approved["revision"],name="changed",workspace="ws")
        self.assertEqual(self.transport.runs,0)

    async def test_pause_resume_does_not_duplicate_published_branch(self):
        self.transport.hold=True
        await self.approve(await self.start())
        async with asyncio.timeout(3):
            while self.transport.runs!=1:await asyncio.sleep(.001)
        q=await self.call(self.flow,"pause",id=self.key)
        self.assertEqual(q["status"],"paused");self.assertFalse(q["built"])
        self.transport.hold=False
        await self.call(self.flow,"resume",id=self.key)
        q=await self.wait("complete")
        self.assertTrue(q["built"]);self.assertEqual(self.transport.runs,1)

class FactoryFlowHTTP(unittest.IsolatedAsyncioTestCase):
    async def test_endpoint_is_authenticated_and_no_client_pass(self):
        import os,secrets
        from unittest.mock import patch
        from aiohttp.test_utils import TestClient,TestServer
        from backend.contract import Contract
        from backend.server import create_app
        with patch.dict(os.environ,{"COLAB_AGENT_ACCESS":"write","COLAB_REVIEW_PROJECT":"P","COLAB_REVIEW_ROOT":"","COLAB_REVIEW_BRANCH":"","COLAB_REVIEW_COMMIT":""}):
            token=secrets.token_urlsafe(36)
            app=create_app("flow",token,providers={},probe=AsyncMock(return_value={}),strict=True)
            async with TestClient(TestServer(app)) as api:
                info=await (await api.get("/v1/hello",params={"api":"3","nonce":secrets.token_hex(16)})).json()
                auth={"Authorization":Contract("flow",token,info["epoch"]).bearer.decode()}
                route="/v1/agent/factory-flow";body=dict(op="status",id="a"*32,project="P",epoch=info["epoch"])
                self.assertEqual((await api.post(route,json=body)).status,401)
                self.assertEqual((await api.post(route,json=body,headers=auth)).status,404)
                self.assertEqual((await api.post(route,json=dict(body,project="other"),headers=auth)).status,403)
                self.assertEqual((await api.post(route,json=dict(body,built=True),headers=auth)).status,400)

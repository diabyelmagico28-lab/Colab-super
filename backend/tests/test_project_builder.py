import asyncio
import base64
import io
import json
import sqlite3
import unittest
import zipfile
from types import SimpleNamespace
from unittest.mock import AsyncMock
from aiohttp import web
from backend.app_plans import ApplicationPlans
from backend.pool import Pool
from backend.project_builder import ProjectBuilder, _source

APP="""import 'package:flutter/material.dart';
void main() => runApp(const MyApp());
class MyApp extends StatelessWidget {
 const MyApp({super.key});
 Widget build(BuildContext c) => const MaterialApp(home: Scaffold(body: Text('Counter')));
}
"""
TEST="""import 'package:flutter_test/flutter_test.dart';
import 'package:fixture_app/main.dart' as app;
void main() {
 testWidgets('counter label', (tester) async {
 app.main(); await tester.pumpAndSettle(); expect(find.text('Counter'), findsOneWidget);
 });
}
"""
PLAN=dict(title="Counter",requirements=["Show an offline counter"],acceptance=["Open app => Counter appears"],questions=[])


class BuilderTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.db=sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.agent=SimpleNamespace(db=self.db,scope="fixture",mode="write",review=SimpleNamespace(project="P",root="",branch="",commit=""),jobs=SimpleNamespace(pool=Pool("host")),pin=AsyncMock())
        self.plans=ApplicationPlans(self.agent,planner=AsyncMock(return_value=(PLAN,"fixture")))
        self.addAsyncCleanup(self.plans.close)
        self.generator=AsyncMock(side_effect=[(APP,"fixture-model"),(TEST,"fixture-model")])
        self.builder=ProjectBuilder(self.plans,generator=self.generator)
        self.addAsyncCleanup(self.builder.close)
        self.plan="a"*32;self.job="b"*32

    async def planreq(self,op,**fields):
        return await self.plans.handle(dict(op=op,project="P",epoch=self.agent.jobs.pool.epoch,**fields),None)

    async def req(self,op,**fields):
        return await self.builder.handle(dict(op=op,project="P",epoch=self.agent.jobs.pool.epoch,**fields),None)

    async def approved(self):
        await self.planreq("create",id=self.plan,idea="Offline counter")
        await asyncio.gather(*self.plans.running.values())
        p=await self.planreq("status",id=self.plan)
        return await self.planreq("approve",id=self.plan,revision=p["revision"],approval=p["approval"])

    async def test_approved_only_and_real_zip_seal_idempotent(self):
        p=await self.approved()
        with self.assertRaises(web.HTTPConflict):
            await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"]-1,name="fixture_app")
        started=await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"],name="fixture_app")
        self.assertEqual(started["status"],"generating")
        repeat=await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"],name="fixture_app")
        self.assertEqual(repeat["id"],self.job)
        await asyncio.gather(*self.builder.running.values())
        r=await self.req("status",id=self.job)
        self.assertEqual(r["status"],"source_ready");self.assertFalse(r["verified"]);self.assertFalse(r["built"])
        self.assertEqual(self.generator.await_count,2)
        artifact=await self.req("artifact",id=self.job,revision=r["revision"])
        data=base64.b64decode(artifact["bytes"])
        self.assertEqual(len(data),artifact["size"])
        self.assertEqual(__import__("hashlib").sha256(data).hexdigest(),artifact["sha256"])
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            self.assertEqual(set(z.namelist()),{"pubspec.yaml","lib/main.dart","test/app_test.dart","README.md"})
            self.assertEqual(z.read("lib/main.dart").decode(),APP)
            self.assertEqual(z.read("test/app_test.dart").decode(),TEST)
        with self.assertRaises(web.HTTPConflict):
            await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"],name="another_app")

    async def test_cancel_and_scope_revoke_never_produce_artifact(self):
        p=await self.approved()
        gate=asyncio.Event()
        async def generate(*args):await gate.wait();return APP,"fixture"
        self.builder.generator=generate
        r=await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"],name="fixture_app")
        await asyncio.sleep(0)
        r=await self.req("cancel",id=self.job,revision=r["revision"])
        self.assertEqual(r["status"],"cancelled")
        await asyncio.gather(*self.builder.running.values())
        with self.assertRaises(web.HTTPConflict):
            await self.req("artifact",id=self.job,revision=r["revision"])

    async def test_explicit_retry_uses_same_approved_binding_and_new_revision(self):
        p=await self.approved()
        self.builder.generator=AsyncMock(side_effect=[(APP+"// TODO","fixture"),(APP,"fixture"),(TEST,"fixture")])
        await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"],name="fixture_app")
        await asyncio.gather(*self.builder.running.values())
        failed=await self.req("status",id=self.job)
        self.assertEqual(failed["status"],"failed")
        with self.assertRaises(web.HTTPConflict):
            await self.req("retry",id=self.job,revision=failed["revision"]-1)
        started=await self.req("retry",id=self.job,revision=failed["revision"])
        self.assertEqual(started["attempts"],2)
        await asyncio.gather(*self.builder.running.values())
        self.assertEqual((await self.req("status",id=self.job))["status"],"source_ready")

    async def test_revoked_approved_spec_fails_closed(self):
        p=await self.approved()
        gate=asyncio.Event()
        async def generate(*args):await gate.wait();return APP,"fixture"
        self.builder.generator=generate
        await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"],name="fixture_app")
        await asyncio.sleep(0)
        await self.planreq("pause",id=self.plan,revision=p["revision"])
        gate.set()
        await asyncio.gather(*self.builder.running.values())
        r=await self.req("status",id=self.job)
        self.assertEqual(r["status"],"failed");self.assertEqual(r["reason"],"scope_changed")
        self.assertNotIn("sha256",r)
        with self.assertRaises(web.HTTPConflict):
            await self.req("artifact",id=self.job,revision=r["revision"])

    async def test_model_malicious_import_and_invalid_name_denied(self):
        p=await self.approved()
        with self.assertRaises(web.HTTPBadRequest):
            await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"],name="../unsafe")
        self.builder.generator=AsyncMock(return_value=(APP+"import 'dart:io';","fixture"))
        await self.req("start",id=self.job,plan=self.plan,planRevision=p["revision"],name="fixture_app")
        await asyncio.gather(*self.builder.running.values())
        r=await self.req("status",id=self.job)
        self.assertEqual(r["status"],"failed")
        self.assertEqual(r["reason"],"invalid_source")
        self.assertNotIn("sha256",r)


class SourceGuard(unittest.TestCase):
    def test_reject_duplicate_json_unknown_imports_skip_and_false_check(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):_source('{"source":"a","source":"b"}',"app","fixture_app")
        for code in (APP+"import 'package:bad/bad.dart';", APP+"// TODO", APP+"import 'dart:ffi';"):
            with self.assertRaises(web.HTTPUnprocessableEntity):_source(json.dumps({"source":code}),"app","fixture_app")
        for code in (TEST.replace("find.text('Counter')","find.text('Counter', key: ValueKey('counter'))"), TEST.replace("expect(find.text('Counter'), findsOneWidget)","expect(true, true)"), TEST.replace("testWidgets('counter label'","testWidgets('counter label', skip: true")):
            with self.assertRaises(web.HTTPUnprocessableEntity):_source(json.dumps({"source":code}),"test","fixture_app")


class BuilderHttp(unittest.IsolatedAsyncioTestCase):
    async def test_scope_and_signed_server_route(self):
        import os,secrets
        from unittest.mock import patch
        from aiohttp.test_utils import TestClient,TestServer
        from backend.contract import Contract
        from backend.server import create_app
        with patch.dict(os.environ,{"COLAB_AGENT_ACCESS":"write","COLAB_REVIEW_PROJECT":"P","COLAB_REVIEW_ROOT":"","COLAB_REVIEW_BRANCH":"","COLAB_REVIEW_COMMIT":""}):
            token=secrets.token_urlsafe(36)
            app=create_app("builder",token,providers={},probe=AsyncMock(return_value={}),strict=True)
            async with TestClient(TestServer(app)) as api:
                info=await (await api.get("/v1/hello",params={"api":"2","nonce":secrets.token_hex(16)})).json()
                auth={"Authorization":Contract("builder",token,info["epoch"]).bearer.decode()}
                route="/v1/agent/project-builder"
                body=dict(op="status",project="P",epoch=info["epoch"],id="a"*32)
                self.assertEqual((await api.post(route,json=body)).status,401)
                self.assertEqual((await api.post(route,json=body,headers=auth)).status,404)
                self.assertEqual((await api.post(route,json=dict(body,project="Q"),headers=auth)).status,403)
                self.assertEqual((await api.post(route,json=dict(body,epoch="old"),headers=auth)).status,409)
                self.assertEqual((await api.post(route,json=dict(body,op=[]),headers=auth)).status,400)


class SmallModelPrompt(unittest.IsolatedAsyncioTestCase):
    async def test_test_generator_receives_UI_hints_not_implementation(self):
        from unittest.mock import patch
        from backend.project_builder import propose_source
        source=APP.replace("'Counter'","'Counter' /* internal_implementation_marker */")
        with patch("backend.project_builder._complete",new=AsyncMock(return_value=(json.dumps({"source":TEST}),"fixture"))) as complete:
            code,model=await propose_source(None,None,PLAN,"fixture_app","test",source)
            payload=json.loads(complete.await_args.args[2])
            self.assertNotIn("appSource",payload)
            self.assertNotIn("internal_implementation_marker",json.dumps(payload))
            self.assertIn({"kind":"Text","value":"Counter"},payload["publicWidgetHints"])
            self.assertEqual(code,TEST)

class ExplicitVisibleContractRegression(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.spec={"title":"Task status","requirements":["Named task","Exact status"],"acceptance":[
            "Open app => The app displays a task named 'Read a book'; the text widget with ValueKey 'task-status' displays 'Pending'",
            "Tap Toggle => The text widget with ValueKey 'task-status' displays 'Done'"],"questions":[]}
    def test_real_prefixed_app_and_visible_test_contradictions_blocked(self):
        from backend.project_builder import exact_owner_source,owner_visible_contract
        c=owner_visible_contract(self.spec)
        self.assertEqual(c["keyed"],{"task-status":["Pending","Done"]})
        for bad in ["Text('Task: Read a book')","Text('Status: $_taskStatus', key: ValueKey('task-status'))"]:
            with self.assertRaises(web.HTTPUnprocessableEntity):exact_owner_source(bad,self.spec,"app")
        for bad in ["expect(find.text('Task: Read a book'), findsOneWidget);","expect(find.text('Status: Pending'), findsOneWidget);"]:
            with self.assertRaises(web.HTTPUnprocessableEntity):exact_owner_source(bad,self.spec,"test")
        exact_owner_source("Text('Read a book'); Text(_taskStatus, key: ValueKey('task-status'));",self.spec,"app")
        exact_owner_source("Text('$_taskStatus', key: ValueKey('task-status'));",self.spec,"app")
        exact_owner_source("expect(find.text('Pending'), findsOneWidget);",self.spec,"test")
    async def test_source_generator_retries_known_contradiction_without_hiding_tests(self):
        from backend.project_builder import propose_source
        from unittest.mock import patch,AsyncMock
        bad=APP.replace("Text('Counter')","Text('Task: Read a book')")
        good=APP.replace("Text('Counter')","Text('Read a book')")
        # Fixture code formatting varies; ensure this is a real replacement.
        if bad==APP:
            bad=APP.replace("'Counter'","'Task: Read a book'")
            good=APP.replace("'Counter'","'Read a book'")
        self.assertNotEqual(bad,good)
        mocked=AsyncMock(side_effect=[(json.dumps({"source":bad}),"local"),(json.dumps({"source":good}),"local")])
        with patch("backend.project_builder._complete",mocked):
            result,_=await propose_source(None,None,self.spec,"fixture_app","app")
        self.assertIn("Read a book",result);self.assertNotIn("Task: Read a book",result)
        self.assertEqual(mocked.await_count,2)
        data=json.loads(mocked.await_args.args[2])
        self.assertIn("exactVisibleContract",data)

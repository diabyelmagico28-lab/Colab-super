import asyncio
import base64
import io
import json
import sqlite3
import unittest
import zipfile
from types import SimpleNamespace
from unittest.mock import AsyncMock,patch
from aiohttp import web
from backend.app_plans import ApplicationPlans
from backend.pool import Pool
from backend.project_builder import ProjectBuilder,seal
from backend.project_verifier import ProjectVerifier,independent_guard,verify_archive,checked_evidence,repair_source,propose_independent
from backend.tests.test_project_builder import APP, TEST, PLAN

INDEPENDENT=TEST.replace("expect(find.text('Counter'), findsOneWidget);","expect(find.text('Counter'), findsOneWidget); await tester.pump(); expect(find.text('Not present'), findsNothing);")
BASE=seal({"pubspec.yaml":"name: fixture_app\n","lib/main.dart":APP,"test/app_test.dart":TEST,"README.md":"fixture\n"})


def evidence(b,passed=True,**extra):
    return dict(runner="isolated_lab",sourceSha=b["sourceSha"],independentSha=b["independentSha"],
                analyzeExit=0,visibleExit=0,independentExit=0 if passed else 1,
                visibleTests=1,independentTests=1,skipped=0,**extra)


class VerificationGuard(unittest.IsolatedAsyncioTestCase):
    async def test_independent_does_not_receive_implementation(self):
        with patch("backend.project_verifier._complete",new=AsyncMock(return_value=(json.dumps({"body":INDEPENDENT[INDEPENDENT.index("void main()"):]}),"local"))) as complete:
            code,model=await propose_independent(None,None,PLAN,"fixture_app")
            prompt=json.loads(complete.await_args.args[2])
            self.assertEqual(set(prompt),{"package","requirements","acceptance"})
            self.assertNotIn(APP,json.dumps(prompt));self.assertNotIn(TEST,json.dumps(prompt))
            self.assertIn("import 'package:flutter/material.dart';",code)
            self.assertIn(INDEPENDENT[INDEPENDENT.index("void main()"):].strip(),code)
            self.assertEqual(complete.await_args.kwargs["schema"]["required"],["body"])

    def test_reject_cosmetic_duplicate_test(self):
        duplicate=TEST.replace("counter label","Cosmetic name").replace("tester","t").replace("app.main();","// harmless comment\n app.main();")
        with self.assertRaises(web.HTTPUnprocessableEntity):independent_guard(duplicate,TEST,"fixture_app")
        self.assertEqual(independent_guard(INDEPENDENT,TEST,"fixture_app"),INDEPENDENT)

    def test_semantic_same_action_sequence_different_finder_rejected(self):
        visible=TEST.replace("expect(find.text('Counter'), findsOneWidget);","await tester.tap(find.byKey(ValueKey('go'))); await tester.pumpAndSettle(); expect(find.descendant(of: find.byKey(ValueKey('counter')), matching: find.text('1'), matchRoot: true), findsOneWidget); expect(find.text('Counter'), findsOneWidget);")
        equivalent=visible.replace("find.descendant(of: find.byKey(ValueKey('counter')), matching: find.text('1'), matchRoot: true)","find.text('1')").replace("counter label","other title")
        with self.assertRaises(web.HTTPUnprocessableEntity):independent_guard(equivalent,visible,"fixture_app")
    def test_pinned_bundle_and_evidence(self):
        bundle=verify_archive(BASE,INDEPENDENT,"fixture_app")
        with zipfile.ZipFile(io.BytesIO(base64.b64decode(bundle["bytes"]))) as z:
            self.assertEqual(z.read("lib/main.dart").decode(),APP)
            self.assertEqual(z.read("test/app_test.dart").decode(),TEST)
            self.assertEqual(z.read("test/independent_acceptance_test.dart").decode(),INDEPENDENT)
        self.assertTrue(checked_evidence(evidence(bundle),BASE["sha256"],bundle["independentSha"]))
        for x in [dict(evidence(bundle),sourceSha="0"*64),dict(evidence(bundle),runner="client")]:
            with self.assertRaises(web.HTTPUnprocessableEntity):checked_evidence(x,BASE["sha256"],bundle["independentSha"])
        self.assertFalse(checked_evidence(dict(evidence(bundle),independentTests=0),BASE["sha256"],bundle["independentSha"]))
        self.assertFalse(checked_evidence(dict(evidence(bundle),skipped=1),BASE["sha256"],bundle["independentSha"]))

    async def test_repair_preserves_hidden_and_visible_tests_and_can_rollback(self):
        calls=[]
        async def runner(b):
            calls.append(b)
            return evidence(b,passed=len(calls)==2)
        proposal=AsyncMock(return_value=APP.replace("'Counter'","'Counter fixed'"))
        result=await repair_source(BASE,INDEPENDENT,"fixture_app",runner,proposal)
        self.assertEqual(result["status"],"verified")
        self.assertEqual(proposal.await_args.args[0],APP)
        self.assertEqual(set(proposal.await_args.args[1]),{"analyzeExit","visibleExit","independentExit"})
        self.assertNotIn(INDEPENDENT,str(proposal.await_args))
        self.assertEqual(calls[0]["independentSha"],calls[1]["independentSha"])
        self.assertEqual(result["artifact"]["files"]["test/app_test.dart"],BASE["files"]["test/app_test.dart"])
        self.assertNotEqual(result["artifact"]["sha256"],BASE["sha256"])
        bad=await repair_source(BASE,INDEPENDENT,"fixture_app",AsyncMock(side_effect=lambda b:evidence(b,False)),AsyncMock(return_value=APP))
        self.assertEqual(bad["status"],"blocked");self.assertEqual(bad["artifact"],BASE)

    async def test_source_repair_receives_only_structured_analyzer_location(self):
        # Real model returned the identical app source after receiving only
        # exit codes, despite an undefined Flutter TextTheme getter at line 51.
        calls=[]
        async def runner(b):
            calls.append(b)
            if len(calls)==1:
                return dict(evidence(b,False),analyzeExit=1,visibleExit=1,
                    analysisIssues=[{"path":"lib/main.dart","line":51,"column":46,"code":"undefined_getter"},
                                    {"path":"test/independent_acceptance_test.dart","line":2,"column":3,"code":"secret_fixture"},
                                    {"path":"lib/main.dart","line":1,"column":2,"code":"not real; secret"}],
                    hiddenLog="NEVER FORWARD THIS")
            return evidence(b)
        propose=AsyncMock(return_value=APP.replace("'Counter'","'Counter fixed'"))
        result=await repair_source(BASE,INDEPENDENT,"fixture_app",runner,propose)
        self.assertEqual(result["status"],"verified")
        self.assertEqual(propose.await_args.args[1]["analysisIssues"],
            [{"path":"lib/main.dart","line":51,"column":46,"code":"undefined_getter"}])
        self.assertNotIn("NEVER FORWARD THIS",str(propose.await_args))
        self.assertNotIn("secret_fixture",str(propose.await_args))
        self.assertEqual(calls[0]["independentSha"],calls[1]["independentSha"])

    async def test_empty_success_never_calls_repair_or_passes(self):
        async def runner(b):return dict(evidence(b),independentTests=0)
        propose=AsyncMock()
        result=await repair_source(BASE,INDEPENDENT,"fixture_app",runner,propose)
        self.assertEqual(result["status"],"blocked")
        propose.assert_not_called()


class VerifierRoute(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.db=sqlite3.connect(":memory:");self.addCleanup(self.db.close)
        self.agent=SimpleNamespace(db=self.db,scope="fixture",mode="write",review=SimpleNamespace(project="P",root="",branch="",commit=""),jobs=SimpleNamespace(pool=Pool("host")),pin=AsyncMock())
        self.plans=ApplicationPlans(self.agent,planner=AsyncMock(return_value=(PLAN,"fixture")))
        self.addAsyncCleanup(self.plans.close)
        self.builder=ProjectBuilder(self.plans,generator=AsyncMock(side_effect=[(APP,"fixture"),(TEST,"fixture")]))
        self.addAsyncCleanup(self.builder.close)
        self.verifier=ProjectVerifier(self.builder,generator=AsyncMock(return_value=(INDEPENDENT,"fixture")))
        self.addAsyncCleanup(self.verifier.close)
        self.plan="a"*32;self.job="b"*32;self.check="c"*32
    async def call(self,service,op,**d):
        return await service.handle(dict(op=op,project="P",epoch=self.agent.jobs.pool.epoch,**d),None)
    async def setup_source(self):
        await self.call(self.plans,"create",id=self.plan,idea="counter")
        await asyncio.gather(*self.plans.running.values())
        p=await self.call(self.plans,"status",id=self.plan)
        p=await self.call(self.plans,"approve",id=self.plan,revision=p["revision"],approval=p["approval"])
        await self.call(self.builder,"start",id=self.job,plan=self.plan,planRevision=p["revision"],name="fixture_app")
        await asyncio.gather(*self.builder.running.values())
        return await self.call(self.builder,"status",id=self.job)
    async def test_duplicate_first_candidate_retried_without_source_context(self):
        source=await self.setup_source()
        self.verifier.generator=AsyncMock(side_effect=[(TEST,"fixture"),(INDEPENDENT,"fixture")])
        await self.call(self.verifier,"prepare",id=self.check,builder=self.job,builderRevision=source["revision"])
        await asyncio.gather(*self.verifier.running.values())
        r=await self.call(self.verifier,"status",id=self.check)
        self.assertEqual(r["status"],"prepared")
        self.assertEqual(self.verifier.generator.await_count,2)
        self.assertEqual(self.verifier.generator.await_args.kwargs,{"variant":1})
        self.assertNotIn(APP,str(self.verifier.generator.await_args))
        self.assertNotIn(TEST,str(self.verifier.generator.await_args))
    async def test_source_bound_prepare_and_never_accept_client_pass(self):
        source=await self.setup_source()
        await self.call(self.verifier,"prepare",id=self.check,builder=self.job,builderRevision=source["revision"])
        await asyncio.gather(*self.verifier.running.values())
        state=await self.call(self.verifier,"status",id=self.check)
        self.assertEqual(state["status"],"prepared");self.assertFalse(state["verified"])
        self.assertEqual(state["sourceSha"],source["sha256"])
        artifact=await self.call(self.verifier,"artifact",id=self.check,revision=state["revision"])
        self.assertFalse(artifact["built"])
        with self.assertRaises(web.HTTPBadRequest):await self.call(self.verifier,"pass",id=self.check,verified=True)
        with self.assertRaises(web.HTTPConflict):await self.call(self.verifier,"artifact",id=self.check,revision=state["revision"]-1)


class VerifierHttp(unittest.IsolatedAsyncioTestCase):
    async def test_public_client_cannot_claim_pass_or_retrieve_other_scope(self):
        import os,secrets
        from aiohttp.test_utils import TestClient,TestServer
        from backend.contract import Contract
        from backend.server import create_app
        with patch.dict(os.environ,{"COLAB_AGENT_ACCESS":"write","COLAB_REVIEW_PROJECT":"P","COLAB_REVIEW_ROOT":"","COLAB_REVIEW_BRANCH":"","COLAB_REVIEW_COMMIT":""}):
            token=secrets.token_urlsafe(36)
            app=create_app("verifier",token,providers={},probe=AsyncMock(return_value={}),strict=True)
            async with TestClient(TestServer(app)) as api:
                info=await (await api.get("/v1/hello",params={"api":"3","nonce":secrets.token_hex(16)})).json()
                auth={"Authorization":Contract("verifier",token,info["epoch"]).bearer.decode()}
                route="/v1/agent/project-verifier";body=dict(op="status",id="a"*32,project="P",epoch=info["epoch"])
                self.assertEqual((await api.post(route,json=body)).status,401)
                self.assertEqual((await api.post(route,json=body,headers=auth)).status,404)
                self.assertEqual((await api.post(route,json=dict(body,project="other"),headers=auth)).status,403)
                self.assertEqual((await api.post(route,json=dict(body,op="pass",verified=True),headers=auth)).status,400)


class ExternalRunnerGuard(unittest.TestCase):
    def test_machine_report_counts_only_real_nonhidden_tests(self):
        from tools.flutter_verify_runner import count_tests,machine_success
        records=[[],{"type":"testDone","hidden":True,"skipped":False},
                 {"type":"testDone","hidden":False,"skipped":False},
                 {"type":"testDone","hidden":False,"skipped":True},
                 {"type":"done","success":False}]
        self.assertEqual(count_tests("\n".join(json.dumps(x) for x in records)),(2,1))
        self.assertEqual(count_tests("\n".join(json.dumps(x) for x in records[:-1])),(0,1))
        self.assertFalse(machine_success("\n".join(json.dumps(x) for x in records)))
        good=[{"type":"testDone","hidden":False,"skipped":False,"result":"success"},{"type":"done","success":True}]
        self.assertTrue(machine_success("\n".join(json.dumps(x) for x in good)))
        self.assertFalse(machine_success(json.dumps({"type":"done","success":True})))

    def test_extract_only_source_analyzer_issue_locations(self):
        from tools.flutter_verify_runner import source_analyzer_issues
        raw=("  error • The getter headline4 isn't defined • lib/main.dart:51:46 • undefined_getter\n"
             "  error • NEVER FORWARD • test/independent_acceptance_test.dart:2:3 • undefined_getter\n"
             "  warning • fake • ../../secret:2:3 • undefined_getter\n"
             "  error • injection • lib/main.dart:2:3 • not valid; secret\n")
        self.assertEqual(source_analyzer_issues(raw),
            [{"path":"lib/main.dart","line":51,"column":46,"code":"undefined_getter"}])

    def test_refuses_changed_source_or_non_matching_bundle(self):
        import tempfile,pathlib
        from tools.flutter_verify_runner import _extract
        bundle=verify_archive(BASE,INDEPENDENT,"fixture_app")
        bad=io.BytesIO()
        with zipfile.ZipFile(bad,"w") as z:
            for path in bundle["files"]:
                if path=="lib/main.dart":
                    info=zipfile.ZipInfo(path);info.external_attr=0o120777<<16;z.writestr(info,"../../secret")
                else:z.writestr(path,"fake")
        data=bad.getvalue()
        symlink=dict(bundle,bytes=base64.b64encode(data).decode(),size=len(data),sha256=__import__("hashlib").sha256(data).hexdigest())
        for mutation in (dict(bundle,sourceSha="f"*64),dict(bundle,sha256="0"*64),symlink):
            with tempfile.TemporaryDirectory() as tmp:
                with self.assertRaises(ValueError):_extract(mutation,pathlib.Path(tmp))

    def test_sandbox_has_outer_network_and_inner_capability_drop(self):
        from tools.flutter_verify_runner import _sandbox,_probe_command
        from pathlib import Path
        sdk=Path("/fixture/sdk");pub=Path("/fixture/pub");root=Path("/tmp/fixture");work=root/"project"
        # Model a Linux namespace identity for portable command inspection.
        # No unshare/bwrap guard is disabled in production.
        with patch("tools.flutter_verify_runner.os.readlink", return_value="net:[4026531993]") as net:
            args=_sandbox(sdk,pub,root,work,["test","--no-pub"])
            probe=_probe_command(sdk,pub,root,work)
        self.assertEqual(net.call_count,2)
        net.assert_called_with("/proc/self/ns/net")
        self.assertIn("net:[4026531993]",args)
        self.assertIn("net:[4026531993]",probe)
        self.assertEqual(args[0],"/usr/bin/unshare")
        self.assertIn("--net",args[:args.index("--")])
        self.assertIn("--disable-userns",args)
        self.assertIn("--cap-drop",args)
        self.assertEqual(args[args.index("--cap-drop")+1],"ALL")
        self.assertIn("--clearenv",args)
        self.assertIn("--ro-bind",args)
        self.assertEqual(probe[-3],"/usr/bin/python3")

    def test_sandbox_cannot_construct_without_linux_namespace(self):
        from tools.flutter_verify_runner import _sandbox
        from pathlib import Path
        sdk=Path("/fixture/sdk");pub=Path("/fixture/pub");root=Path("/tmp/fixture");work=root/"project"
        with patch("tools.flutter_verify_runner.os.readlink",side_effect=FileNotFoundError("/proc/self/ns/net")):
            with self.assertRaises(FileNotFoundError):
                _sandbox(sdk,pub,root,work,["test","--no-pub"])

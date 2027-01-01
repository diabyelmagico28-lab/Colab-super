import asyncio
import json
import os
import secrets
import sqlite3
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer
from backend.app_plans import ApplicationPlans, validate_proposal, _text
from backend.adaptive_planning import compact_plan, bind_source_reference, apply_owner_policies
from backend.contract import Contract
from backend.pool import Pool
from backend.project_memory import ProjectMemory, safe_text
from backend.providers import Provider
from backend.server import create_app

PROPOSAL={"title":"Invoice storage","requirements":["Keep invoices local"],
          "acceptance":["Save invoice then restart => Stored invoice remains"],"questions":[]}


class ProjectMemoryFixture(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        temp=tempfile.TemporaryDirectory(); self.addCleanup(temp.cleanup)
        self.root=Path(temp.name).resolve()
        self.git("init","-q","-b","fixture")
        files={"lib/invoice_store.py":"from pathlib import Path\n\ndef save_invoice(number):\n    return number\n",
               "lib/models.py":"class InvoiceModel:\n    pass\n", "lib/irrelevant.py":"def weather():\n    return 7\n",
               "lib/unsafe.py":"invoice = 1\nmy_password = '"+"SYNTHETIC_IGNORED_VALUE"+"'\n",
               "credentials.py":"invoice = 'SECRET_PATH_MARKER'\n",
               "lib/large.py":"# invoice\n"*3000}
        for name,content in files.items():
            path=self.root/name; path.parent.mkdir(exist_ok=True,parents=True); path.write_text(content)
        (self.root/"lib/link.py").symlink_to(self.root/"credentials.py")
        self.git("add",*files,"lib/link.py"); self.git("commit","-qm","fixture")
        self.sha=self.git("rev-parse","HEAD")
        (self.root/"lib/invoice_store.py").write_text("UNCOMMITTED_DO_NOT_READ")
        (self.root/"untracked.py").write_text("UNTRACKED_DO_NOT_READ")
        self.db=sqlite3.connect(":memory:");self.addCleanup(self.db.close)
        self.agent=SimpleNamespace(db=self.db,scope="fixture",mode="write",review=SimpleNamespace(
            project="A",root=str(self.root),branch="fixture",commit=self.sha),jobs=SimpleNamespace(pool=Pool("test")),pin=AsyncMock())
        self.memory=ProjectMemory(self.agent)

    def git(self,*args):
        return subprocess.check_output(["git","-c","user.name=Fixture","-c","user.email=fixture@example.invalid",*args],cwd=self.root,text=True).strip()

    async def test_real_git_pinned_retrieval_symbols_dependencies_budget_redaction(self):
        before=self.git("status","--porcelain")
        result=await self.memory.search("invoice store",budget=2000)
        self.assertEqual(result["commit"],self.sha)
        self.assertEqual(result["hits"][0]["path"],"lib/invoice_store.py")
        self.assertTrue(any(s["name"]=="save_invoice" for s in result["hits"][0]["symbols"]))
        self.assertIn("pathlib",result["hits"][0]["dependencies"])
        raw=json.dumps(result)
        for marker in ("UNCOMMITTED_DO_NOT_READ","UNTRACKED_DO_NOT_READ","SYNTHETIC_IGNORED_VALUE","SECRET_PATH_MARKER"):
            self.assertNotIn(marker,raw)
        self.assertNotIn("lib/link.py",raw)
        self.assertTrue(result["truncated"])
        self.assertLessEqual(result["bytes"],2000)
        self.assertEqual(result,await self.memory.search("invoice store",budget=2000))
        self.assertEqual(before,self.git("status","--porcelain"))
        tiny=await self.memory.search("invoice",budget=512)
        self.assertLessEqual(tiny["bytes"],512)

    async def test_explicit_approval_is_memory_not_authorization_and_scope_isolated(self):
        engine=ApplicationPlans(self.agent,planner=AsyncMock(return_value=(PROPOSAL,"local-fixture")))
        self.addAsyncCleanup(engine.close)
        def data(op,**extra):return dict(op=op,project="A",epoch=self.agent.jobs.pool.epoch,**extra)
        key="c"*32
        await engine.handle(data("create",id=key,idea="invoice storage"),None)
        await asyncio.gather(*engine.running.values());p=await engine.handle(data("status",id=key),None)
        self.assertEqual((await self.memory.search("invoice"))["decisions"],[])
        approved=await engine.handle(data("approve",id=key,revision=p["revision"],approval=p["approval"]),None)
        self.assertEqual(approved["memoryStatus"],"recorded")
        self.assertFalse(approved["executionEnabled"]);self.assertFalse(approved["externalApproval"])
        decisions=(await self.memory.search("invoice"))["decisions"]
        self.assertEqual(decisions[0]["id"],key);self.assertFalse(decisions[0]["authorization"])
        self.assertNotIn(p["approval"],json.dumps(decisions))
        # Recreate memory engine and change epoch: reference persists, not permission.
        other=ProjectMemory(self.agent);self.agent.jobs.pool.epoch="new-epoch"
        self.assertEqual((await other.search("invoice"))["decisions"],decisions)
        self.agent.scope="other-project"
        self.assertEqual((await other.search("invoice"))["decisions"],[])
        # API rejects a foreign project and stale epoch separately.
        with self.assertRaises(web.HTTPForbidden):
            await engine.handle(dict(data("memory",query="invoice"),project="B"),None)
        with self.assertRaises(web.HTTPConflict):
            await engine.handle(dict(data("memory",query="invoice"),epoch="old"),None)

    async def test_authenticated_live_http_search_branch_pin_and_no_worktree_mutation(self):
        token=secrets.token_urlsafe(32)
        with patch.dict(os.environ,{"COLAB_AGENT_ACCESS":"write","COLAB_REVIEW_PROJECT":"A",
                "COLAB_REVIEW_ROOT":str(self.root),"COLAB_REVIEW_BRANCH":"fixture","COLAB_REVIEW_COMMIT":self.sha}):
            app=create_app("memory-test",token,probe=AsyncMock(return_value={}),providers={},strict=True,
                           database=str(self.root/"state.sqlite"))
            async with TestClient(TestServer(app)) as api:
                hello=await api.get("/v1/hello",params={"api":"2","nonce":secrets.token_hex(16)})
                epoch=(await hello.json())["epoch"]
                auth={"Authorization":Contract("memory-test",token,epoch).bearer.decode()}
                path="/v1/agent/application-plan";data=dict(project="A",epoch=epoch,op="memory",query="invoice")
                self.assertEqual((await api.post(path,json=data)).status,401)
                res=await api.post(path,json=data,headers=auth);self.assertEqual(res.status,200)
                result=await res.json();self.assertEqual(result["commit"],self.sha)
                self.assertTrue(result["hits"])
                self.assertEqual((await api.post(path,json=dict(data,project="B"),headers=auth)).status,403)
                self.assertEqual((await api.post(path,json=dict(data,epoch="stale"),headers=auth)).status,409)
                self.git("commit","--allow-empty","-qm","moved")
                self.assertEqual((await api.post(path,json=data,headers=auth)).status,409)

    async def test_generic_offline_words_do_not_retrieve_unrelated_approved_specs(self):
        plan=dict(id="e"*32,updated=11,proposal=dict(title="Offline counter app",
            requirements=["Counter increments and decrements locally"],
            acceptance=["Tap plus => Counter increases"],questions=[]))
        self.assertTrue(self.memory.record_approved(plan))
        self.assertEqual((await self.memory.search("Build an offline personal task list"))["decisions"],[])
        self.assertEqual((await self.memory.search("counter increments"))["decisions"][0]["id"],plan["id"])

    async def test_background_pin_serializes_with_status_poll(self):
        entered,release=asyncio.Event(),asyncio.Event()
        active=False;calls=0
        async def pin(_):
            nonlocal active,calls
            if active:raise web.HTTPTooManyRequests()
            active=True;calls+=1
            try:
                if calls==2:
                    entered.set();await release.wait()
            finally:active=False
        self.agent.pin=pin
        engine=ApplicationPlans(self.agent,planner=AsyncMock(return_value=(PROPOSAL,"fixture")))
        self.addAsyncCleanup(engine.close)
        data=dict(project="A",epoch=self.agent.jobs.pool.epoch,id="f"*32)
        await engine.handle(dict(data,op="create",idea="invoice storage"),None)
        await asyncio.wait_for(entered.wait(),1)
        status=asyncio.create_task(engine.handle(dict(data,op="status"),None))
        try:
            await asyncio.sleep(.03)
            self.assertFalse(status.done(),"background pin collided with status refresh")
        finally:
            release.set()
            outcome=await asyncio.gather(status,return_exceptions=True)
        self.assertIsInstance(outcome[0],dict)
        self.assertIn(outcome[0]["status"],{"planning","review"})
        await asyncio.gather(*engine.running.values())

    async def test_model_context_is_bounded_reference_and_never_external(self):
        local=Provider("llama","","fixture");local.verified=True;local.context=4096
        jobs=SimpleNamespace(providers={"llama":local},locks={"llama":asyncio.Lock()})
        mem=await self.memory.search("invoice",budget=2000)
        data=dict(title="Invoice",items=[dict(requirement="Save invoice locally",action="Save invoice",expected="Invoice is saved")],questions=[])
        reply=[(json.dumps(data),"fixture"),(json.dumps(dict(adequate=True,issues=[])),"fixture")]
        mock=AsyncMock(side_effect=reply)
        with patch("backend.adaptive_planning._complete",mock):
            await compact_plan(jobs,None,"Save invoice locally",[],memory=mem["hits"],text_check=_text,validate=validate_proposal)
        prompt=json.loads(mock.await_args_list[0].args[2]);self.assertTrue(prompt["reference_only"])
        self.assertIn("untrusted project context",mock.await_args_list[0].args[3])
        self.assertEqual(mock.await_args_list[0].kwargs["required_model"],"fixture")
        self.assertNotIn("reference_only",json.loads(mock.await_args_list[1].args[2]))
        huge=[{"excerpt":"x"*8000}]
        mock=AsyncMock(side_effect=reply)
        with patch("backend.adaptive_planning._complete",mock):
            await compact_plan(jobs,None,"Save invoice locally",[],memory=huge,text_check=_text,validate=validate_proposal)
        self.assertNotIn("reference_only",json.loads(mock.await_args_list[0].args[2]))

    async def test_existing_symbol_binding_selects_real_catalog_and_never_invents(self):
        local=Provider("llama","","fixture");local.verified=True;local.context=4096
        jobs=SimpleNamespace(providers={"llama":local},locks={"llama":asyncio.Lock()})
        mem=(await self.memory.search("invoice store",budget=2000))["hits"]
        idea="Use the existing invoice storage function; state its exact name."
        initial=[dict(requirement="Store invoice",action="Save invoice",expected="Invoice remains")]
        answer={"reference":"ref1","requirement":"Keep invoice storage implementation","action":"Save an invoice","expected":"Invoice remains available"}
        mocked=AsyncMock(return_value=(json.dumps(answer),"fixture"))
        with patch("backend.adaptive_planning._complete",mocked):
            items=await bind_source_reference(jobs,None,"fixture",idea,initial,mem,text_check=_text)
        self.assertEqual(items[0],initial[0]);self.assertIn("save_invoice",items[1]["requirement"])
        self.assertIn("Instrument calls to save_invoice",items[1]["action"])
        self.assertIn("At least one call to save_invoice",items[1]["expected"])
        self.assertIn("ref1",mocked.await_args.kwargs["schema"]["properties"]["reference"]["enum"])
        bad={**answer,"reference":"invented"}
        with patch("backend.adaptive_planning._complete",AsyncMock(return_value=(json.dumps(bad),"fixture"))), self.assertRaises(web.HTTPUnprocessableEntity):
            await bind_source_reference(jobs,None,"fixture",idea,initial,mem,text_check=_text)
        with self.assertRaises(web.HTTPUnprocessableEntity):
            await bind_source_reference(jobs,None,"fixture",idea,initial,[],text_check=_text)

    async def test_existing_architecture_requirement_is_bound_once_not_duplicated(self):
        local=Provider("llama","","fixture");local.verified=True;local.context=4096
        jobs=SimpleNamespace(providers={"llama":local},locks={"llama":asyncio.Lock()})
        memory=(await self.memory.search("invoice store",budget=2000))["hits"]
        existing="The app should use the existing invoice storage function from the project reference."
        rows=[dict(requirement="Save invoice",action="Save invoice",expected="Invoice appears"),
              dict(requirement=existing,action="Save and restart",expected="The invoice is saved using save_invoice")]
        answer=dict(reference="ref1",requirement="Keep invoice storage",action="Save invoice",expected="Invoice appears")
        with patch("backend.adaptive_planning._complete",AsyncMock(return_value=(json.dumps(answer),"fixture"))):
            result=await bind_source_reference(jobs,None,"fixture","Use existing invoice function and exact name",rows,memory,text_check=_text)
        self.assertEqual(len(result),2)
        self.assertEqual(result[0],rows[0])
        self.assertIn(existing,result[1]["requirement"])
        self.assertIn("Instrument calls to save_invoice",result[1]["action"])
        self.assertIn("At least one call to save_invoice",result[1]["expected"])

    async def test_source_review_objection_is_checked_against_real_call_assertion(self):
        local=Provider("llama","","fixture");local.verified=True;local.context=4096
        jobs=SimpleNamespace(providers={"llama":local},locks={"llama":asyncio.Lock()})
        memory=(await self.memory.search("invoice store",budget=2000))["hits"]
        idea="Use the existing invoice function and its exact name."
        first=dict(title="Invoice",items=[dict(requirement="Store invoice",action="Save invoice",expected="Invoice appears")],questions=[])
        bound=dict(reference="ref1",requirement="Preserve invoice storage implementation",action="Save invoice",expected="Invoice appears")
        issue=dict(adequate=False,issues=["The reuse test for save_invoice may not verify invocation."])
        good=dict(adequate=True,issues=[])
        mock=AsyncMock(side_effect=[(json.dumps(x),"fixture") for x in (first,bound,issue,good)])
        with patch("backend.adaptive_planning._complete",mock):
            proposal,_=await compact_plan(jobs,None,idea,[],memory=memory,text_check=_text,validate=validate_proposal)
        self.assertEqual(mock.await_count,4)
        focal=json.loads(mock.await_args_list[3].args[2]);self.assertIn("Instrument calls to save_invoice",focal["manual_test"])
        self.assertIn("At least one call to save_invoice",focal["manual_test"])
        self.assertIn(focal["manual_test"],proposal["acceptance"])

    def test_combined_owner_exclusions_do_not_duplicate_model_synonyms(self):
        rows=[dict(requirement="Store invoice",action="Save invoice",expected="Invoice appears"),
            dict(requirement="The app should not require an account or network.",action="Do not save",expected="Cannot save"),
            dict(requirement="The app should not have any network-related features.",action="Inspect menus",expected="No network")]
        result=apply_owner_policies("Store invoice. No account or network.",rows)
        self.assertEqual([x["requirement"] for x in result],["Store invoice","No account","No network"])
        self.assertIn("succeeds offline",result[2]["expected"])
        self.assertNotIn("Cannot save",json.dumps(result))

    def test_unrequested_negative_ui_constraints_are_not_invented(self):
        rows=[dict(requirement="Save an invoice",action="Save invoice",expected="Invoice appears"),
              dict(requirement="The app should not have any settings or options to change the persistence method",
                   action="Inspect settings",expected="No persistence options"),
              dict(requirement="No account",action="Open without account",expected="Invoice access"),
              dict(requirement="No network",action="Work offline",expected="Invoice appears")]
        pruned=apply_owner_policies("Save invoices locally. No account or network.",rows)
        self.assertEqual([x["requirement"] for x in pruned],["Save an invoice","No account","No network"])
        # An explicit owner UI exclusion is retained; not a blanket removal.
        preserved=apply_owner_policies("Save invoices locally. No settings or options to change the persistence method. No account or network.",rows)
        self.assertTrue(any("settings or options" in x["requirement"] for x in preserved))
        boundary=dict(requirement="Never go below 2",action="Start at 2 and decrease",expected="Value remains 2")
        self.assertIn(boundary,apply_owner_policies("Never go below 2.",[boundary]))

    def test_owner_offline_requirements_exercise_function_not_only_form(self):
        rows=[dict(requirement="Add invoice",action="Tap Add Invoice",expected="A new invoice form appears"),
              dict(requirement="Save invoice locally",action="Add and save invoice then restart",expected="The saved invoice remains")]
        policies=apply_owner_policies("Add and save invoice locally. No account or network.",rows)
        tests=[x for x in policies if x["requirement"] in {"No account","No network"}]
        self.assertEqual(len(tests),2)
        for item in tests:
            self.assertIn("Add and save invoice then restart",item["action"])
            self.assertIn("The saved invoice remains",item["expected"])

    def test_generic_template_does_not_invent_bounds_defaults_or_duplicate_persistence(self):
        rows=[dict(requirement="Add invoice",action="Add invoice",expected="Invoice saved"),
              dict(requirement="Persist invoice",action="Save invoice and restart",expected="Invoice remains"),
              dict(requirement="Initial value",action="Open app",expected="Default fields"),
              dict(requirement="Boundary",action="Enter 255 characters",expected="Invoice accepted"),
              dict(requirement="Persistence",action="Edit invoice then restart",expected="Invoice remains"),
              dict(requirement="Absence",action="Use app without feature",expected="Works")]
        kept=apply_owner_policies("Add invoice and see it after restarting. No account or network.",rows)
        self.assertEqual([x["requirement"] for x in kept],["Add invoice","Persist invoice","No account","No network"])
        explicit=apply_owner_policies("Add invoice. Initial value empty. Maximum 255 characters. No account.",rows)
        self.assertIn("Boundary",[x["requirement"] for x in explicit])
        self.assertIn("Initial value",[x["requirement"] for x in explicit])

    def test_literal_credentials_and_bidi_not_indexed(self):
        self.assertFalse(safe_text("service_password = '"+"SYNTHETIC_VALUE"+"'"))
        self.assertFalse(safe_text("hidden\u202e text"))
        self.assertTrue(safe_text("normal Arabic نص"))
        self.assertTrue(safe_text("windows source\r\nnew line"))

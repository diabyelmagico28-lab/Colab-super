import asyncio
import json
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from aiohttp import web

from backend.adaptive_planning import staged_plan, compact_plan, local_profile, criterion_relevant, uncovered_prohibitions, apply_owner_policies, normalize_preconditions, missing_setup, _is_implementation_question
from backend.app_plans import _text, validate_proposal
from backend.providers import Provider
from backend.chat_stream import upstream

IDEA = "Personal offline list supports add and delete, without an account."
OUTLINE = {"title":"Offline List","requirements":["Add list items","Delete list items","No account required"],
           "questions":[]}
CRITERIA = [
    {"action":"Add a new list item","expected":"The named item appears in the list"},
    {"action":"Delete an existing list item","expected":"The item is no longer displayed"},
    {"action":"Open the list without creating an account","expected":"The list is accessible without an account"},
]


class AdaptivePlanning(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        local=Provider("llama","","fixture-model")
        local.verified=True; local.context=4096
        external=Provider("gemini","","fixture-cloud")
        external.verified=True
        self.jobs=SimpleNamespace(providers={"llama":local,"gemini":external},
                                  locks={"llama":asyncio.Lock(),"gemini":asyncio.Lock()})

    async def test_bounded_local_steps_have_owner_context_and_critic(self):
        replies=[OUTLINE,*CRITERIA,{"adequate":True,"issues":[]}]
        calls=[]
        async def model(jobs,client,prompt,system,**opts):
            calls.append((json.loads(prompt),opts))
            return json.dumps(replies[len(calls)-1]),"fixture-model"
        with patch("backend.adaptive_planning._complete",model):
            result,name=await staged_plan(self.jobs,None,IDEA,[],[],text_check=_text,validate=validate_proposal)
        self.assertEqual(name,"fixture-model")
        self.assertEqual(len(calls),5)
        self.assertEqual([c[1]["output_limit"] for c in calls],[512,224,224,224,256])
        self.assertTrue(all(c[1]["required_model"]=="fixture-model" for c in calls))
        self.assertEqual(calls[0][0]["owner_idea"],IDEA)
        self.assertEqual(calls[-1][0]["owner_idea"],IDEA)
        self.assertEqual(calls[1][0]["selected_requirement"],OUTLINE["requirements"][0])
        self.assertNotIn("owner_idea",calls[1][0])
        self.assertEqual(len(result["acceptance"]),3)
        self.assertTrue(all(" => " in c for c in result["acceptance"]))
        self.assertNotIn("execution",result)

    async def test_compact_plan_retains_independent_review_and_per_requirement_criteria(self):
        data={"title":"Offline list","questions":[],"items":[
            {"requirement":req,**criterion} for req,criterion in zip(OUTLINE["requirements"],CRITERIA)]}
        mocked=AsyncMock(side_effect=[(json.dumps(data),"fixture-model"),
                                      (json.dumps({"adequate":True,"issues":[]}),"fixture-model")])
        with patch("backend.adaptive_planning._complete",mocked):
            proposal,name=await compact_plan(self.jobs,None,IDEA,[],text_check=_text,validate=validate_proposal)
        self.assertEqual(name,"fixture-model")
        self.assertEqual(len(proposal["acceptance"]),3)
        self.assertEqual(mocked.await_count,2)
        self.assertEqual(local_profile(self.jobs)["strategy"],"compact_quality")
        self.jobs.providers["llama"].context=2048
        self.assertEqual(local_profile(self.jobs)["strategy"],"staged_quality")

    async def test_compact_no_memory_does_not_request_invented_checklist_features(self):
        # A real 7B model emitted persistence, invented numeric bounds, and
        # absence of buttons in a fully specified simple app. The compact
        # instructions must constrain these categories even without RAG.
        data={"title":"Reading timer","questions":[],"items":[{
            "requirement":"Show elapsed seconds",
            "action":"Start the reading timer",
            "expected":"Elapsed seconds increase"}]}
        mock=AsyncMock(side_effect=[(json.dumps(data),"fixture-model"),
            (json.dumps({"adequate":True,"issues":[]}),"fixture-model")])
        with patch("backend.adaptive_planning._complete",mock):
            result,_=await compact_plan(self.jobs,None,"A reading timer shows elapsed seconds.",[],
                memory=[],text_check=_text,validate=validate_proposal)
        first=mock.await_args_list[0].args[3]
        critic=mock.await_args_list[1].args[3]
        self.assertIn("Only include a category when explicitly requested",first)
        self.assertIn("Omit every unrequested category",first)
        self.assertIn("Reject invented bounds, persistence, or absent features",critic)
        self.assertEqual(result["requirements"],["Show elapsed seconds"])
        self.assertEqual(mock.await_count,2)

    async def test_compact_critic_rejects_and_never_accepts_a_second_failure(self):
        data={"title":"Offline list","questions":[],"items":[
            {"requirement":req,**criterion} for req,criterion in zip(OUTLINE["requirements"],CRITERIA)]}
        bad={"adequate":False,"issues":["No offline behavior"]}
        mocked=AsyncMock(side_effect=[(json.dumps(obj),"fixture-model") for obj in (data,bad,data,bad)])
        with patch("backend.adaptive_planning._complete",mocked), self.assertRaises(web.HTTPUnprocessableEntity):
            await compact_plan(self.jobs,None,IDEA,[],text_check=_text,validate=validate_proposal)
        self.assertEqual(mocked.await_count,4)

    async def test_implementation_question_is_not_owner_clarification(self):
        bad=dict(OUTLINE,questions=["How can I implement the buttons?"])
        mock=AsyncMock(return_value=(json.dumps(bad),"fixture-model"))
        with patch("backend.adaptive_planning._complete",mock), self.assertRaises(web.HTTPUnprocessableEntity):
            await staged_plan(self.jobs,None,IDEA,[],[],text_check=_text,validate=validate_proposal)
        self.assertEqual(mock.await_count,2)

    async def test_critic_cannot_be_bypassed_when_spec_inadequate(self):
        inadequate={"adequate":False,"issues":["Missing the owner's no-account constraint"]}
        replies=[OUTLINE,*CRITERIA,inadequate,OUTLINE,*CRITERIA,inadequate]
        mock=AsyncMock(side_effect=[(json.dumps(x),"fixture-model") for x in replies])
        with patch("backend.adaptive_planning._complete",mock), self.assertRaises(web.HTTPUnprocessableEntity):
            await staged_plan(self.jobs,None,IDEA,[],[],text_check=_text,validate=validate_proposal)
        self.assertEqual(mock.await_count,10)

    async def test_missing_local_provider_never_uses_cloud(self):
        self.jobs.providers.pop("llama")
        self.assertIsNone(local_profile(self.jobs))
        mock=AsyncMock()
        with patch("backend.adaptive_planning._complete",mock), self.assertRaises(web.HTTPServiceUnavailable):
            await staged_plan(self.jobs,None,IDEA,[],[],text_check=_text,validate=validate_proposal)
        mock.assert_not_awaited()

    def test_relevance_guard_rejects_another_features_generic_criterion(self):
        self.assertFalse(criterion_relevant("Persist the chosen language across restart",
            ["Choose dark theme"],"Choose dark theme","Background becomes dark"))
        self.assertTrue(criterion_relevant("Persist the chosen language across restart",
            ["Choose dark theme"],"Choose language and reopen app","Chosen language remains saved"))
        self.assertFalse(criterion_relevant("Sort invoices by due date",
            ["Search invoices by title"],"Search invoices by title","Matching invoices appear"))
        self.assertTrue(criterion_relevant("Sort invoices by due date",
            ["Search invoices by title"],"Sort by due date","Invoices appear in date order"))
        self.assertTrue(criterion_relevant("Reject orders below two units",
            ["Add an item"],"Enter 1 unit","Minimum quantity is 2"))


    def test_real_small_model_plural_tap_is_same_action_not_another_feature(self):
        # Replayed from the actual model response; "taps" vs "tap" caused
        # an otherwise concrete and independently reviewable plan to fail.
        others=["On launch display title Cup Tracker", "Tap Add cup to increment by one each tap",
                "Tap Reset from count 2; count shows 0"]
        self.assertTrue(criterion_relevant("Two taps show '2'",others,
            "Tap the Add cup button twice", "The count displays 2"))
        self.assertFalse(criterion_relevant("Two taps show '2'",others,
            "Press Reset", "The count displays 0"))

    def test_legitimate_boundary_and_persistence_paraphrases_and_missing_constraints(self):
        self.assertTrue(criterion_relevant("Minimum order quantity is two",
            ["First launch has default two"],"Enter one unit","The minimum stays 2"))
        self.assertTrue(criterion_relevant("Persistence across restarts",
            ["Add an invoice"],"Save an invoice and reopen the application","The invoice is retained"))
        self.assertEqual(list(uncovered_prohibitions("No background sync. Never upload personal photos.",
            ["No background sync", "Never upload personal photos"])),[])
        self.assertEqual(list(uncovered_prohibitions("No background sync. Never upload personal photos.",
            ["No background sync", "Provide photo upload"])),["Never upload personal photos"])

    def test_compound_prohibitions_cannot_be_partially_covered(self):
        self.assertEqual(list(uncovered_prohibitions("Without account or network. No other screens.",
            ["No account"])), ["Without account or network", "No other screens"])
        self.assertEqual(list(uncovered_prohibitions("Without account or network. No other screens.",
            ["No login", "No internet", "No other screens"])), [])

    async def test_missing_constraints_get_targeted_repair_not_full_rewrite(self):
        idea="An invoice list can add invoices. No email notifications. No automatic export."
        original={"title":"Invoice list","questions":[],"items":[{
            "requirement":"Add invoices", "action":"Add a named invoice", "expected":"Invoice appears"}]}
        fixes={"check_1":{"action":"Add invoice without email notifications","expected":"Invoice saved, no email notifications"},
               "check_2":{"action":"Add invoice and inspect export queue","expected":"No automatic export occurs"}}
        mock=AsyncMock(side_effect=[(json.dumps(x),"fixture-model") for x in
            (original,fixes,{"adequate":True,"issues":[]})])
        with patch("backend.adaptive_planning._complete",mock):
            proposal,_=await compact_plan(self.jobs,None,idea,[],text_check=_text,validate=validate_proposal)
        self.assertEqual(proposal["requirements"],["Add invoices","No email notifications","No automatic export"])
        self.assertEqual(proposal["acceptance"][0],"Add a named invoice => Invoice appears")
        self.assertEqual(json.loads(mock.await_args_list[1].args[2])["checks"],
                         {"check_1":"No email notifications","check_2":"No automatic export"})

    async def test_critic_distinguishes_requested_nonpersistence_from_retention(self):
        # Actual CPU critic explicitly objected to the correct reset-on-restart
        # criterion for "No persistence". Both reviewer prompts must explain
        # the opposite expectations without accepting a negative verdict.
        idea="Reading counter increments once per tap. No persistence."
        draft={"title":"Reading counter","questions":[],"items":[{
            "requirement":"Increment the reading counter", "action":"Tap the counter button",
            "expected":"Counter increments by one"}]}
        reject={"adequate":False,"issues":["No persistence conflicts with the reset observation"]}
        mock=AsyncMock(side_effect=[(json.dumps(x),"fixture-model") for x in
            (draft,reject,draft,reject)])
        with patch("backend.adaptive_planning._complete",mock),self.assertRaises(web.HTTPUnprocessableEntity):
            await compact_plan(self.jobs,None,idea,[],text_check=_text,validate=validate_proposal)
        critic=mock.await_args_list[1].args[3]
        self.assertIn("For explicitly forbidden persistence, change state and restart; the changed state must NOT be retained",critic)
        self.assertEqual(mock.await_count,4)

    async def test_explicit_offline_policy_preserves_actual_primary_operation(self):
        idea="An invoice list can add invoices. No account. No network."
        original={"title":"Invoice list","questions":[],"items":[{
            "requirement":"Add invoices", "action":"Add a named invoice", "expected":"Invoice appears"},
            {"requirement":"No network","action":"Disconnect internet and add invoice","expected":"Invoice cannot be saved"}]}
        mock=AsyncMock(side_effect=[(json.dumps(x),"fixture-model") for x in
            (original,{"adequate":True,"issues":[]})])
        with patch("backend.adaptive_planning._complete",mock):
            proposal,_=await compact_plan(self.jobs,None,idea,[],text_check=_text,validate=validate_proposal)
        self.assertEqual(mock.await_count,2)
        self.assertEqual(set(proposal["requirements"]),{"Add invoices","No account","No network"})
        self.assertTrue(any("Disconnect network" in c and "Add a named invoice" in c and
                            "Invoice appears" in c and "succeeds offline" in c for c in proposal["acceptance"]))
        self.assertFalse(any("cannot be saved" in c for c in proposal["acceptance"]))
        self.assertEqual(apply_owner_policies("Network is optional",original["items"]),original["items"])

    def test_normalization_uses_stated_boundary_and_never_changes_observed_values(self):
        a,e=normalize_preconditions("Never go below 10", "Decrease quantity again", "Quantity remains 10")
        self.assertIn("boundary 10",a); self.assertEqual(e,"Quantity remains 10")
        a,e=normalize_preconditions("Persist quantity across restart", "Set quantity to 17 then restart", "Quantity displays 17")
        self.assertIn("previous value remains",e)
        a,e=normalize_preconditions("Persist quantity across restart", "Set quantity to 17 then restart", "Quantity displays 2")
        self.assertEqual(e,"Quantity displays 2")

    def test_bound_crossing_and_engineering_question_validation(self):
        a,e=normalize_preconditions("Never go below 3", "Tap Minus again", "Value remains 3")
        self.assertIn("boundary 3",a)
        self.assertFalse(missing_setup("Never go below 3",a,e))
        self.assertTrue(missing_setup("Never go below 3","Decrease until the value is 3",e))
        self.assertTrue(_is_implementation_question("How is the chosen theme persisted across app launches?"))
        self.assertFalse(_is_implementation_question("How will the user choose a theme?"))

    async def test_focused_review_resolves_only_anchored_objections(self):
        idea="An invoice list supports adding invoices."
        requirement="Add a named invoice to the list"
        data={"title":"Invoice list","questions":[],"items":[{
            "requirement":requirement,"action":"Add an invoice named February","expected":"February invoice appears in the list"}]}
        issue={"adequate":False,"issues":[f"The requirement '{requirement}' lacks a concrete action."]}
        good={"adequate":True,"issues":[]}
        mock=AsyncMock(side_effect=[(json.dumps(x),"fixture-model") for x in (data,issue,good)])
        with patch("backend.adaptive_planning._complete",mock):
            proposal,_=await compact_plan(self.jobs,None,idea,[],text_check=_text,validate=validate_proposal)
        self.assertEqual(mock.await_count,3)
        focused=json.loads(mock.await_args_list[2].args[2])
        self.assertEqual(focused["owner_requirement"],requirement)
        self.assertEqual(focused["manual_test"],proposal["acceptance"][0])
        # A confirmed objection remains failed after the bounded second round.
        mock=AsyncMock(side_effect=[(json.dumps(x),"fixture-model") for x in
            (data,issue,issue,data,issue,issue)])
        with patch("backend.adaptive_planning._complete",mock), self.assertRaises(web.HTTPUnprocessableEntity):
            await compact_plan(self.jobs,None,idea,[],text_check=_text,validate=validate_proposal)
        self.assertEqual(mock.await_count,6)

    def test_limits_only_apply_to_structured_local_generation(self):
        provider=self.jobs.providers["llama"]
        messages=[{"role":"user","content":"idea"}]
        _,normal=upstream(provider,messages)
        _,bounded=upstream(provider,messages,schema={"type":"object"},output_limit=128)
        self.assertEqual(normal["max_tokens"],4096//3)
        self.assertEqual(bounded["max_tokens"],128)
        self.assertNotIn("response_format",normal)

class LocalPlanningDeadline(unittest.IsolatedAsyncioTestCase):
    def test_only_verified_local_planning_gets_bounded_multiturn_budget(self):
        from types import SimpleNamespace
        import asyncio
        from backend.adaptive_planning import planning_deadline,planning_call_deadline
        plain=SimpleNamespace(providers={},locks={})
        self.assertEqual(planning_deadline(plain),190)
        provider=SimpleNamespace(verified=True,model="fixture",context=4096)
        local=SimpleNamespace(providers={"llama":provider},locks={"llama":asyncio.Lock()})
        self.assertEqual(planning_deadline(local),600)
        provider.verified=False
        self.assertEqual(planning_deadline(local),190)
        self.assertEqual(planning_call_deadline(224),175)
        self.assertEqual(planning_call_deadline(850),300)
        self.assertEqual(planning_call_deadline(100000),300)
    async def test_existing_model_call_default_and_planner_specific_bound(self):
        from backend.adaptive_planning import _planning_complete
        from unittest.mock import AsyncMock,patch
        complete=AsyncMock(return_value=("{}", "fixture"))
        with patch("backend.adaptive_planning._complete",complete):
            await _planning_complete(None,None,"prompt","system",output_limit=850)
        self.assertEqual(complete.await_args.kwargs["timeout_seconds"],300)
        from backend.agent_planner import _complete
        with self.assertRaises(ValueError):
            await _complete(None,None,"prompt","system",timeout_seconds=301)

class ExplicitNegativeScope(unittest.TestCase):
    def test_ephemeral_state_is_not_positive_persistence(self):
        requirement="No persistent storage"
        a="Tap Toggle to Done then restart the app"
        e="The status resets to Pending"
        self.assertFalse(missing_setup(requirement,a,e))
        self.assertTrue(criterion_relevant(requirement,[],a,e))
        self.assertTrue(missing_setup(requirement,a,"The status remains Done"))
        self.assertTrue(missing_setup(requirement,"Inspect the UI",e))
        self.assertEqual(normalize_preconditions(requirement,a,e),(a,e))
        self.assertTrue(missing_setup("Persist status across restart",a,e))
    def test_explicit_oxford_comma_scope_covers_each_term(self):
        from backend.adaptive_planning import explicit_prohibitions
        idea="No accounts, network, persistent storage, add, delete, or other screens."
        self.assertEqual(set(explicit_prohibitions(idea)),
            {"No accounts","No network","No persistent storage","No add","No delete","No other screens"})
        self.assertEqual(list(uncovered_prohibitions(idea,["No accounts","No network","No persistent storage","No add or delete","No other screens"])),[])
        self.assertIn("No delete",list(uncovered_prohibitions(idea,["No accounts","No network","No persistent storage","No add","No other screens"])))
        self.assertEqual(explicit_prohibitions("No account, then show the user's task."),["No account"])
    def test_owner_ephemeral_policy_uses_actual_operation_and_restart(self):
        items=[{"requirement":"Toggle a task","action":"Tap Toggle","expected":"Status changes"},
               {"requirement":"No persistent storage","action":"Tap Toggle then restart","expected":"Status remains changed"}]
        revised=apply_owner_policies("Toggle a task. No persistent storage.",items)
        req=next(x for x in revised if x["requirement"]=="No persistent storage")
        self.assertIn("restart",req["action"]);self.assertIn("not retained",req["expected"])
        self.assertFalse(missing_setup(req["requirement"],req["action"],req["expected"]))

class ActualPolicyExpansionRegression(unittest.TestCase):
    def test_initial_at_first_and_duplicate_negative_phrasing_preserved(self):
        # Reproduced from the real Qwen planning output (synthetic task app).
        idea=("Build a simple offline task status app. One screen with a task named Read a book. "
              "At first show Pending in a text widget with ValueKey task-status. "
              "A Toggle button with ValueKey task-toggle switches Pending to Done. "
              "Tapping the same Toggle button again switches Done to Pending. "
              "No accounts, network, persistent storage, add, delete, or other screens.")
        raw=[
            ("Initial value of the task status is 'Pending'","Open the app and check the status","The text widget displays Pending"),
            ("The task status can be toggled between Pending and Done","Tap Toggle","Status changes from Pending to Done"),
            ("The task status can be toggled back from Done to Pending","Tap Toggle again","Status changes from Done to Pending"),
            ("No accounts are used","Try to log in","No login screens are available"),
            ("No network is used","Connect to a network","Status stays unchanged"),
            ("No persistent storage is used","Restart the app","Status stays Pending"),
            ("No add functionality is available","Try to add a new task","No add task functionality is available"),
            ("No delete functionality is available","Try to delete the task","No delete task functionality is available")]
        rows=apply_owner_policies(idea,[dict(requirement=r,action=a,expected=e) for r,a,e in raw])
        self.assertEqual(len(rows),8)
        self.assertTrue(any("Initial value" in x["requirement"] for x in rows))
        self.assertEqual(sum("account" in x["requirement"].lower() for x in rows),1)
        self.assertEqual(sum("network" in x["requirement"].lower() for x in rows),1)
        self.assertEqual(sum("persistent storage" in x["requirement"].lower() for x in rows),1)
        self.assertTrue(any("add" in x["requirement"] and "delete" in x["requirement"] and
                            "add" in x["action"] and "delete" in x["action"] and
                            "add" in x["expected"] and "delete" in x["expected"] for x in rows))
        self.assertEqual(list(uncovered_prohibitions(idea,[x["requirement"] for x in rows])),[])

class ExhaustedOutlineRegression(unittest.IsolatedAsyncioTestCase):
    async def test_actual_full_outline_keeps_initial_and_missing_owner_constraint(self):
        from backend.adaptive_planning import owner_widget_keys,merge_same_initial_observation
        idea=("Build a simple offline task status app. One screen with a task named Read a book. "
              "At first show Pending in a text widget with ValueKey task-status. "
              "A Toggle button with ValueKey task-toggle switches Pending to Done. "
              "Tapping the same Toggle button again switches Done to Pending. "
              "No accounts, network, persistent storage, add, delete, or other screens.")
        raw=[
            ("Show a task named Read a book initially.","Open the app.","The screen displays a task named Read a book."),
            ("Show the status Pending initially.","Open the app.","The status Pending is displayed in a text widget with ValueKey task-status."),
            ("Switch the status from Pending to Done by toggling the button.","Open the app and tap the Toggle button with ValueKey task-toggle.","The status changes to Done in the text widget with ValueKey task-status."),
            ("Switch the status from Done back to Pending by toggling the button again.","Tap the Toggle button with ValueKey task-toggle again.","The status changes back to Pending in the text widget with ValueKey task-status."),
            ("No accounts are used.","Open the app.","No account-related screens or prompts are displayed."),
            ("No network is used.","Open the app.","No network-related screens or prompts are displayed."),
            ("No persistent storage is used.","Open the app, toggle the status, then restart the app.","The status remains unchanged after restarting the app."),
            ("No add functionality is provided.","Open the app.","No option to add new tasks is available.")]
        obj=dict(title="Task Status App",questions=[],items=[dict(requirement=r,action=a,expected=e) for r,a,e in raw])
        provider=Provider("llama","","fixture-model");provider.verified=True;provider.context=4096
        jobs=SimpleNamespace(providers={"llama":provider},locks={"llama":asyncio.Lock()})
        supplement={"check_1":{"action":"Inspect task controls and try to delete the existing task","expected":"No delete control; the named task remains present"}}
        model=AsyncMock(side_effect=[(json.dumps(obj),"fixture-model"),(json.dumps(supplement),"fixture-model"),
                                     ('{"adequate":true,"issues":[]}',"fixture-model")])
        with patch("backend.adaptive_planning._complete",model):
            p,_=await compact_plan(jobs,None,idea,[],text_check=_text,validate=validate_proposal)
        self.assertEqual(len(p["requirements"]),8)
        self.assertEqual(owner_widget_keys(idea),["task-status","task-toggle"])
        self.assertTrue(any("Read a book" in r and "Pending" in r for r in p["requirements"]))
        self.assertTrue(any("add" in r and "delete" in r for r in p["requirements"]))
        self.assertEqual(list(uncovered_prohibitions(idea,p["requirements"])),[])
        self.assertEqual(model.await_count,3)

class NegationInversionRegression(unittest.TestCase):
    def test_actual_model_cannot_convert_no_delete_into_creation(self):
        from backend.adaptive_planning import preserve_missing_operation_absence
        original={"requirement":"No delete","action":"Create a new task with the title 'Test Task'",
                  "expected":"A new task titled 'Test Task' is added to the task list."}
        core={"requirement":"Toggle existing status","action":"Tap Toggle","expected":"Status changes to Done"}
        fixed=preserve_missing_operation_absence("No delete",original,core)
        self.assertEqual(fixed["requirement"],"No delete")
        self.assertIn("Tap Toggle",fixed["action"])
        self.assertIn("deleting",fixed["action"])
        self.assertIn("no delete control",fixed["expected"])
        self.assertNotIn("Test Task",str(fixed))
        valid={"requirement":"No delete","action":"Inspect delete control","expected":"No delete control is available"}
        self.assertIs(preserve_missing_operation_absence("No delete",valid,core),valid)
        self.assertIs(preserve_missing_operation_absence("Delete old tasks",original,core),original)
        self.assertIs(preserve_missing_operation_absence("No automatic export",original,core),original)

class StaticOpeningRegression(unittest.IsolatedAsyncioTestCase):
    async def test_actual_three_open_observations_two_missing_absences(self):
        from backend.adaptive_planning import chosen_primary_operation
        idea=("Build a simple offline task status app. One screen with a task named Read a book. "
              "At first show Pending in a text widget with ValueKey task-status. "
              "A Toggle button with ValueKey task-toggle switches Pending to Done. "
              "Tapping the same Toggle button again switches Done to Pending. "
              "No accounts, network, persistent storage, add, delete, or other screens.")
        raw=[
            ("Initial value of the task status is Pending","Open the app","Text widget with ValueKey task-status displays Pending"),
            ("The task is named Read a book","Open the app","The app displays a task named Read a book"),
            ("A Toggle button with ValueKey task-toggle is present","Open the app","The app displays a Toggle button with ValueKey task-toggle"),
            ("Tapping the Toggle button switches the task status from Pending to Done","Open the app and tap the Toggle button","Text widget with ValueKey task-status displays Done"),
            ("Tapping Toggle again switches Done to Pending","Open the app, tap Toggle, and tap it again","Text widget with ValueKey task-status displays Pending"),
            ("No accounts are used","Open the app","No account prompts"),
            ("No network is used","Open the app","No network information"),
            ("No persistent storage is used","Change status and restart","Status is Pending")]
        obj=dict(title="Task Status App",questions=[],items=[dict(requirement=r,action=a,expected=e) for r,a,e in raw])
        core=chosen_primary_operation(obj["items"])
        self.assertIn("tap the Toggle",core["action"])
        provider=Provider("llama","","fixture-model");provider.verified=True;provider.context=4096
        jobs=SimpleNamespace(providers={"llama":provider},locks={"llama":asyncio.Lock()})
        # Both intentionally wrong generated absence checks: deterministic scope
        # fallback may correct only owner's explicit no-add/no-delete.
        fixes={k:{"action":"Create a new task","expected":"New task is added"} for k in ("check_1","check_2")}
        mocked=AsyncMock(side_effect=[(json.dumps(obj),"fixture-model"),(json.dumps(fixes),"fixture-model"),
                                      ('{"adequate":true,"issues":[]}',"fixture-model")])
        with patch("backend.adaptive_planning._complete",mocked):
            p,_=await compact_plan(jobs,None,idea,[],text_check=_text,validate=validate_proposal)
        self.assertLessEqual(len(p["requirements"]),8)
        self.assertTrue(any("Read a book" in r and "Pending" in r and "task-toggle" in r for r in p["requirements"]))
        self.assertEqual(list(uncovered_prohibitions(idea,p["requirements"])),[])
        self.assertNotIn("New task is added",str(p))
        self.assertTrue(any("no add control" in c and "no delete control" in c for c in p["acceptance"]))

class ContradictoryModelRetentionRegression(unittest.TestCase):
    def test_invented_positive_persistence_does_not_override_explicit_no_storage(self):
        core={"requirement":"Toggle status","action":"Tap Toggle","expected":"Status changes to Done"}
        invented={"requirement":"Persistence: State remains unchanged after closing and reopening",
                  "action":"Toggle and restart","expected":"Status remains Done"}
        rows=apply_owner_policies("Toggle status. No persistent storage.",[core,invented])
        self.assertNotIn(invented,rows)
        self.assertTrue(any(x["requirement"]=="No persistent storage" and "not retained" in x["expected"] for x in rows))
        conflicting=apply_owner_policies("Toggle status. State remains unchanged after reopening. No persistent storage.",[core,invented])
        self.assertIn(invented,conflicting)

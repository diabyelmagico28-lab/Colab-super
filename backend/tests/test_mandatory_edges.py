import json
import unittest
from unittest.mock import AsyncMock,patch
from aiohttp import web
from backend.tests.test_mandatory_acceptance import spec


class SupplementalEdges(unittest.IsolatedAsyncioTestCase):
    async def test_model_selection_cannot_replace_required_graph(self):
        from backend.project_verifier import propose_independent
        from backend.mandatory_acceptance import compile_contract,render_mandatory
        s=spec(start=5)
        model=AsyncMock(return_value=(json.dumps({"scenario":"reset_twice","taps":6}),"fixture"))
        with patch("backend.project_verifier._complete",model):
            code,model_name=await propose_independent(None,None,s,"fixture_app")
        mandatory=render_mandatory(compile_contract(s),s)
        self.assertIn(mandatory[:-2],code)
        self.assertIn('Supplemental reset_twice',code)
        self.assertIn('find.text("11")',code)
        self.assertEqual(code.count("testWidgets("),3)
        self.assertIn("fixture",model_name)
        payload=json.loads(model.await_args.args[2])
        self.assertEqual(set(payload),{"requirements","acceptance"})
        self.assertNotIn("source",payload)

    async def test_bad_selection_reports_rejection_without_weakening_required_test(self):
        from backend.project_verifier import propose_independent
        from backend.mandatory_acceptance import compile_contract,render_mandatory
        s=spec()
        with patch("backend.project_verifier._complete",AsyncMock(return_value=('{"scenario":"reset_twice","taps":6,"expected":"9"}',"fixture"))):
            code,model_name=await propose_independent(None,None,s,"fixture_app")
        self.assertIn(render_mandatory(compile_contract(s),s),code)
        self.assertIn("edge-rejected",model_name)

    def test_all_recipes_render_and_bad_values_reject(self):
        from backend.mandatory_acceptance import compile_contract,render_with_edge
        s=spec();c=compile_contract(s)
        for name in ("reset_twice","two_reset_cycles","restart_then_reset"):
            with self.subTest(name=name):
                code=render_with_edge(c,s,json.dumps({"scenario":name,"taps":6}))
                self.assertEqual(code.count("testWidgets("),3)
                self.assertIn("Supplemental "+name,code)
        for raw in ('{"scenario":"shell","taps":3}','{"scenario":"reset_twice","taps":99}',
                    '{"scenario":"reset_twice","taps":true}','{"scenario":"reset_twice","taps":3,"taps":4}'):
            with self.subTest(raw=raw),self.assertRaises(web.HTTPUnprocessableEntity):
                render_with_edge(c,s,raw)

    async def test_provider_unavailable_or_timeout_is_distinguished_from_rejected_plan(self):
        from backend.project_verifier import propose_independent
        from backend.mandatory_acceptance import compile_contract,render_mandatory
        s=spec()
        for exc in (web.HTTPServiceUnavailable(),TimeoutError()):
            with self.subTest(exc=exc),patch("backend.project_verifier._complete",AsyncMock(side_effect=exc)):
                code,provenance=await propose_independent(None,None,s,"fixture_app")
            self.assertIn(render_mandatory(compile_contract(s),s),code)
            self.assertEqual(provenance,"mandatory-contract; edge-unavailable")
            self.assertEqual(code.count("testWidgets("),2)

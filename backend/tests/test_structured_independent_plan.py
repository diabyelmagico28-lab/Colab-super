import copy,json,unittest
from unittest.mock import AsyncMock,patch
from aiohttp import web
from backend.project_verifier import propose_independent

SPEC={"title":"Timer","requirements":["Tap ValueKey('start') to increment elapsed steps",
      "Show count in ValueKey('steps')","No persistence"],"acceptance":["tap start => count shows 1"],"questions":[]}
PLAN={"cases":[{"name":"repeated and fresh","steps":[
    {"op":"expect","k":"steps","v":"0","n":0},
    {"op":"tap","k":"start","v":"","n":3},
    {"op":"expect","k":"steps","v":"3","n":0},
    {"op":"fresh","k":"","v":"","n":0},
    {"op":"expect","k":"steps","v":"0","n":0}]}]}

class StructuredIndependentPlan(unittest.IsolatedAsyncioTestCase):
    async def test_model_only_supplies_data_and_controller_renders_testwidgets(self):
        mock=AsyncMock(return_value=(json.dumps(PLAN),"local"))
        with patch("backend.project_verifier._complete",mock):
            code,model=await propose_independent(None,None,SPEC,"fixture_app")
        self.assertIn("testWidgets(",code)
        self.assertIn("await tester.pumpWidget(const SizedBox.shrink());",code)
        self.assertEqual(code.count("await tester.tap("),3)
        self.assertIn('find.text("3")',code)
        payload=json.loads(mock.await_args.args[2])
        self.assertEqual(set(payload),{"package","requirements","acceptance","keys"})
        self.assertEqual(set(payload["keys"]),{"start","steps"})
        self.assertEqual(model,"local")

    def test_reject_bad_keys_operations_missing_fresh_and_unbounded_actions(self):
        from backend.independent_test_plan import render_plan
        for change in [
            lambda p:p["cases"][0]["steps"][1].update(k="unapproved"),
            lambda p:p["cases"][0]["steps"][1].update(op="shell"),
            lambda p:p["cases"][0]["steps"][1].update(n=100),
            lambda p:p["cases"][0]["steps"].pop(3),
            lambda p:p["cases"][0]["steps"][1].update(v="ignored data"),
        ]:
            bad=copy.deepcopy(PLAN);change(bad)
            with self.assertRaises(web.HTTPUnprocessableEntity):
                render_plan(json.dumps(bad),SPEC)

    def test_unsupported_complex_spec_falls_back_and_no_unknown_keys(self):
        from backend.independent_test_plan import supports_spec,render_plan
        self.assertTrue(supports_spec(SPEC))
        self.assertFalse(supports_spec(dict(SPEC,requirements=SPEC["requirements"]+["Type text and swipe list"])))
        self.assertFalse(supports_spec(dict(SPEC,requirements=["Sing a song"])))
        code=render_plan(json.dumps(PLAN),SPEC)
        self.assertIn("void main()",code)
        self.assertIn('ValueKey("steps")',code)

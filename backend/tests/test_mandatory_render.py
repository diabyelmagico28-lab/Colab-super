import unittest
from aiohttp import web
from backend.tests.test_mandatory_acceptance import spec

class MandatoryRenderTests(unittest.IsolatedAsyncioTestCase):
    async def test_trusted_graph_runs_without_a_model_generating_required_assertions(self):
        from unittest.mock import AsyncMock,patch
        from backend.project_verifier import propose_independent
        candidate=spec(start=5)
        with patch("backend.project_verifier._complete",AsyncMock(return_value=("{}", "fixture"))):
            code,model=await propose_independent(None,None,candidate,"fixture_app")
        self.assertTrue(model.startswith("mandatory-contract"))
        self.assertIn('ValueKey("books")',code)
        self.assertIn('find.text("9")',code)
        self.assertIn('find.text("5")',code)
        self.assertIn('find.text("Add book")',code)
        self.assertIn('find.text("Clear")',code)
        self.assertIn('await tester.pumpWidget(const SizedBox.shrink());',code)
        self.assertIn('not a cold OS process restart',code)
        self.assertGreaterEqual(code.count("testWidgets("),2)

    def test_required_graph_covers_state_changed_before_fresh_and_reset(self):
        from backend.mandatory_acceptance import compile_contract,mandatory_cases
        c=compile_contract(spec())
        graph=mandatory_cases(c)
        first,second=[x["steps"] for x in graph["cases"]]
        self.assertIn({"op":"expect","k":"books","v":"4","n":0},first)
        self.assertEqual(first[-2:],[
            {"op":"tap","k":"clear","v":"","n":1},{"op":"expect","k":"books","v":"0","n":0}])
        i=next(i for i,x in enumerate(second) if x["op"]=="fresh")
        self.assertEqual(second[i-1]["v"],"3")
        self.assertEqual(second[i+1]["v"],"0")
        self.assertNotEqual(second[i-1]["v"],second[i+1]["v"])

    async def test_conflicting_approved_spec_never_requests_model_fallback(self):
        from unittest.mock import AsyncMock,patch
        from backend.project_verifier import propose_independent
        candidate=spec();candidate["acceptance"][2]=candidate["acceptance"][2].replace("'2'","'9'")
        mock=AsyncMock()
        with patch("backend.project_verifier._complete",mock):
            with self.assertRaises(web.HTTPUnprocessableEntity):
                await propose_independent(None,None,candidate,"fixture_app")
        mock.assert_not_called()

    def test_required_reset_exactly_at_approved_example(self):
        from backend.mandatory_acceptance import compile_contract,mandatory_cases
        steps=mandatory_cases(compile_contract(spec()))["cases"][0]["steps"]
        i=steps.index({"op":"expect","k":"books","v":"2","n":0})
        self.assertEqual(steps[i+1:i+3],[
            {"op":"tap","k":"clear","v":"","n":1},
            {"op":"expect","k":"books","v":"0","n":0}])

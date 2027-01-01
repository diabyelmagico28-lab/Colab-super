"""Reject structurally invalid widget matcher use; independently generated tests stay separate."""
import json
import unittest
from unittest.mock import AsyncMock,patch
from aiohttp import web
from backend.project_builder import _source
from backend.project_verifier import independent_guard,propose_independent
from backend.tests.test_project_builder import TEST,PLAN
from backend.tests.test_project_verifier import INDEPENDENT

class IndependentMatcherQuality(unittest.IsolatedAsyncioTestCase):
    def test_actual_finder_matcher_failure_is_rejected_before_sealing(self):
        bad=INDEPENDENT.replace("expect(find.text('Not present'), findsNothing);",
            "expect(find.byKey(ValueKey('cups')).evaluate().first.widget, findsOneWidget);")
        self.assertNotEqual(bad,INDEPENDENT)
        with self.assertRaises(web.HTTPUnprocessableEntity):
            independent_guard(bad,TEST,"fixture_app")
        other=bad.replace("find.byKey(ValueKey('cups')).evaluate().first.widget",
                          "tester.widget<Text>(find.byKey(ValueKey('cups')))")
        with self.assertRaises(web.HTTPUnprocessableEntity):
            _source(json.dumps({"source":other}),"test","fixture_app")

    def test_valid_finders_and_widget_matchers_remain_accepted(self):
        valid=INDEPENDENT.replace("expect(find.text('Not present'), findsNothing);",
            "expect(find.descendant(of: find.byKey(ValueKey('cups')), matching: find.text('0'), matchRoot: true), findsOneWidget);")
        self.assertEqual(independent_guard(valid,TEST,"fixture_app"),valid)
        widget=valid.replace("expect(find.descendant(of: find.byKey(ValueKey('cups')), matching: find.text('0'), matchRoot: true), findsOneWidget);",
            "expect(tester.widget<Text>(find.byKey(ValueKey('cups'))), isA<Text>());")
        self.assertEqual(_source(json.dumps({"source":widget}),"test","fixture_app"),widget)

    async def test_independent_negative_persistence_has_real_lifecycle_guidance(self):
        spec=dict(PLAN,requirements=[*PLAN["requirements"],"No persistence"])
        complete=AsyncMock(return_value=(json.dumps({"body":INDEPENDENT[INDEPENDENT.index("void main()"):]}),"local"))
        with patch("backend.project_verifier._complete",complete):
            await propose_independent(None,None,spec,"fixture_app")
        system=complete.await_args.args[3]
        self.assertIn("dispose the widget tree",system)
        self.assertIn("pumpWidget(const SizedBox.shrink())",system)
        self.assertIn("initial state",system)
        prompt=json.loads(complete.await_args.args[2])
        self.assertEqual(set(prompt),{"package","requirements","acceptance"})
        self.assertNotIn(INDEPENDENT,json.dumps(prompt))

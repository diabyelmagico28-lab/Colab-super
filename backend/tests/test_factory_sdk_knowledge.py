"""Regression tests for SDK-bound guidance; no network or model required."""
import json
import unittest
from unittest.mock import AsyncMock, patch
from backend.tests.test_project_builder import APP, TEST, PLAN

class FactorySDKKnowledge(unittest.IsolatedAsyncioTestCase):
    async def test_generated_app_receives_current_target_and_migration(self):
        from backend.project_builder import propose_source
        complete=AsyncMock(return_value=(json.dumps({"source":APP}),"local"))
        with patch("backend.project_builder._complete",complete):
            await propose_source(None,None,PLAN,"fixture_app","app")
        system=complete.await_args.args[3]
        self.assertIn("Flutter 3.44.0",system)
        self.assertIn("Dart 3.12.0",system)
        self.assertIn("headline4 -> headlineMedium",system)
        self.assertIn("target",system.lower())

    async def test_test_and_repair_receive_bounded_relevant_guidance(self):
        from backend.project_builder import propose_source
        from backend.project_verifier import propose_independent, propose_repair
        complete=AsyncMock(return_value=(json.dumps({"source":TEST}),"local"))
        with patch("backend.project_builder._complete",complete):
            await propose_source(None,None,PLAN,"fixture_app","test",APP)
        self.assertIn("Finder",complete.await_args.args[3])
        self.assertIn("not a Widget",complete.await_args.args[3])
        complete=AsyncMock(return_value=(json.dumps({"body":TEST[TEST.index("void main()"):]}),"local"))
        with patch("backend.project_verifier._complete",complete):
            await propose_independent(None,None,PLAN,"fixture_app")
        self.assertIn("not a Widget",complete.await_args.args[3])
        self.assertEqual(set(json.loads(complete.await_args.args[2])),{"package","requirements","acceptance"})
        complete=AsyncMock(return_value=(json.dumps({"source":APP}),"local"))
        actual=APP+"\n// textTheme.headline4\n"
        with patch("backend.project_verifier._complete",complete):
            await propose_repair(None,None,"fixture_app",actual,{"analyzeExit":1})
        self.assertIn("headline4 -> headlineMedium",complete.await_args.args[3])
        self.assertNotIn("headline1 ->",complete.await_args.args[3])

    def test_sdk_target_matches_factory_workflow_and_unknown_target_rejected(self):
        from backend.flutter_sdk_knowledge import SDK_VERSION,SDK_REVISION,guidance,verify_target_metadata
        from backend.factory_build_workflow import WORKFLOW
        self.assertEqual(WORKFLOW.count("flutter-version: '"+SDK_VERSION+"'"),3)
        self.assertTrue(verify_target_metadata({"frameworkVersion":SDK_VERSION,"frameworkRevision":SDK_REVISION,"dartSdkVersion":"3.12.0"}))
        self.assertFalse(verify_target_metadata({"frameworkVersion":"3.19.0","frameworkRevision":SDK_REVISION,"dartSdkVersion":"3.12.0"}))
        self.assertEqual(guidance("chat"),"")
        self.assertLess(len(guidance("app")),900)
        self.assertNotIn("headline4 ->",guidance("repair",source="void main(){}"))

    def test_runner_rejects_tampered_or_wrong_version_sdk(self):
        import tempfile
        from pathlib import Path
        from backend.flutter_sdk_knowledge import SDK_FILES,SDK_VERSION,SDK_REVISION,verify_installed_sdk
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            version=root/"bin/cache/flutter.version.json"
            version.parent.mkdir(parents=True)
            version.write_text(json.dumps({"frameworkVersion":SDK_VERSION,
                "frameworkRevision":SDK_REVISION,"dartSdkVersion":"3.12.0"}))
            for path in SDK_FILES:
                p=root/path;p.parent.mkdir(parents=True,exist_ok=True);p.write_text("tampered")
            self.assertFalse(verify_installed_sdk(root))
            version.write_text(json.dumps({"frameworkVersion":"3.19.0",
                "frameworkRevision":SDK_REVISION,"dartSdkVersion":"3.12.0"}))
            self.assertFalse(verify_installed_sdk(root))

    async def test_arabic_spec_still_receives_version_bound_technical_guidance(self):
        from backend.project_builder import propose_source
        spec=dict(PLAN,title="عداد",requirements=["زود العداد مع كل ضغطة"],acceptance=["اضغط الزر => يظهر العدد"])
        complete=AsyncMock(return_value=(json.dumps({"source":APP}),"local"))
        with patch("backend.project_builder._complete",complete):
            await propose_source(None,None,spec,"fixture_app","app")
        self.assertIn("Flutter 3.44.0",complete.await_args.args[3])
        self.assertIn("headline4 -> headlineMedium",complete.await_args.args[3])

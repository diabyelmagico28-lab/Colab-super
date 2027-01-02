"""Source-only compiler migration guards, sandbox command binding, orchestrator."""
import unittest
from unittest.mock import AsyncMock, patch
from backend.tests.test_project_builder import APP,TEST
from backend.tests.test_project_verifier import INDEPENDENT,evidence
from backend.project_builder import seal
from backend.project_verifier import repair_source
OLD=APP.replace("Text('Counter')","Text('Counter', style: Theme.of(context).textTheme.headline4)")
if OLD==APP:
    OLD=APP.replace("'Counter'","'Counter', style: Theme.of(context).textTheme.headline4",1)
NEW=OLD.replace("textTheme.headline4","textTheme.headlineMedium")
BASE=seal({"pubspec.yaml":"name: fixture_app\n","lib/main.dart":OLD,
           "test/app_test.dart":TEST,"README.md":"fixture\n"})

class CompilerMigration(unittest.IsolatedAsyncioTestCase):
    def test_only_exact_supported_source_token_changes(self):
        from backend.flutter_sdk_knowledge import safe_sdk_migration
        self.assertTrue(safe_sdk_migration(OLD,NEW))
        self.assertFalse(safe_sdk_migration(OLD,NEW.replace("'Counter'","'Changed'")))
        self.assertFalse(safe_sdk_migration(NEW,OLD))
        self.assertFalse(safe_sdk_migration(OLD,OLD))
        self.assertFalse(safe_sdk_migration(OLD,OLD.replace("headline4","titleLarge")))
        self.assertFalse(safe_sdk_migration(OLD,NEW+"\n// extra"))
        self.assertFalse(safe_sdk_migration("String s = 'textTheme.headline4';","String s = 'textTheme.headlineMedium';"))

    async def test_compiler_candidate_is_checked_with_both_original_tests(self):
        calls=[]
        async def runner(b):
            calls.append(b)
            if len(calls)==1:
                return dict(evidence(b,False),analyzeExit=1,visibleExit=1)
            return evidence(b)
        compiler=AsyncMock(return_value=NEW);model=AsyncMock(return_value=OLD)
        result=await repair_source(BASE,INDEPENDENT,"fixture_app",runner,model,compiler_fix=compiler,max_attempts=1)
        self.assertEqual(result["status"],"verified")
        model.assert_not_awaited()
        self.assertEqual(calls[0]["independentSha"],calls[1]["independentSha"])
        self.assertEqual(calls[0]["files"]["test/app_test.dart"],calls[1]["files"]["test/app_test.dart"])
        self.assertEqual(result["history"][0]["compilerFix"],"candidate")

    async def test_unsafe_compiler_patch_never_passes(self):
        compiler=AsyncMock(return_value=NEW.replace("'Counter'","'Changed'"))
        model=AsyncMock(return_value=OLD)
        runner=AsyncMock(side_effect=lambda b:dict(evidence(b,False),analyzeExit=1,visibleExit=1))
        result=await repair_source(BASE,INDEPENDENT,"fixture_app",runner,model,compiler_fix=compiler,max_attempts=1)
        self.assertEqual(result["status"],"blocked")
        self.assertEqual(result["artifact"],BASE)
        self.assertEqual(result["history"][0]["compilerFix"],"rejected")
        self.assertEqual(runner.await_count,1)
        model.assert_awaited_once()

    def test_compiler_sandbox_only_scratch_lib_writable(self):
        from pathlib import Path
        from tools.flutter_verify_runner import _dart_fix_command
        sdk=Path("/fixture/sdk");pub=Path("/fixture/pub");root=Path("/tmp/fixture");work=root/"project"
        # Command construction fixture: macOS has no /proc/self/ns/net.
        # A real Linux namespace is still required by production execution.
        with patch("tools.flutter_verify_runner.os.readlink", return_value="net:[4026531993]") as net:
            dry=_dart_fix_command(sdk,pub,root,work,apply=False)
            apply=_dart_fix_command(sdk,pub,root,work,apply=True)
        self.assertEqual(net.call_count, 2)
        net.assert_called_with("/proc/self/ns/net")
        self.assertIn("net:[4026531993]", dry)
        self.assertIn("net:[4026531993]", apply)
        for args in (dry,apply):
            for path in ("test","pubspec.yaml","README.md"):
                i=args.index("/work/"+path);self.assertEqual(args[i-2],"--ro-bind")
            self.assertIn("--disable-userns",args)
            self.assertIn("--cap-drop",args);self.assertIn("--net",args)
            self.assertEqual(args[-1],"--code=undefined_getter")
        self.assertEqual(dry[dry.index("/work/lib")-2],"--ro-bind")
        self.assertEqual(apply[apply.index("/work/lib")-2],"--bind")

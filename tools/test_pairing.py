"""Independent checks of notebook pairing display (mock transport; no network)."""
import ast
import asyncio
import contextlib
import io
import os
import time
from urllib.parse import urlparse, parse_qs
from pathlib import Path
import unittest
from unittest.mock import AsyncMock, MagicMock, patch
from urllib.parse import urlsplit

from backend.contract import BASE, source_hash


class NotebookPairingTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        source = Path("tools/notebooks/public.py.txt").read_text()
        tree = ast.parse(source)
        tree.body = [node for node in tree.body if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))]
        process = MagicMock()
        process.poll.return_value = None
        self.state = {"public": "https://fixture.invalid", "epoch": "fixture-epoch",
                      "process": process, "token": "example-fixture-" * 3, "host": "fixture"}
        self.check = AsyncMock()
        self.sleep = AsyncMock()
        self.ns = {
            "S": self.state, "commit": BASE, "source": source_hash(),
            "check": self.check, "urlsplit": urlsplit, "asyncio": MagicMock(sleep=self.sleep),
            "local": "http://127.0.0.1:8787", "require": self.require,"os":os,"time":time,
        }
        exec(compile(tree, "public.py.txt", "exec"), self.ns)

    @staticmethod
    def require(ok, message):
        if not ok:
            raise RuntimeError(message)

    def test_pairing_payload_exact_and_stale_process_rejected(self):
        self.assertEqual(self.ns["pairing_code"]().split("|"), [
            "COLABSUPER1", BASE, source_hash(), self.state["public"], self.state["token"],
        ])
        self.state["process"].poll.return_value = 1
        with self.assertRaises(RuntimeError):
            self.ns["pairing_code"]()

    async def test_declined_private_confirmation_never_displays_secret(self):
        with patch("builtins.input", return_value=""), contextlib.redirect_stdout(io.StringIO()) as output:
            await self.ns["show_pairing"]()
        self.assertNotIn(self.state["token"], output.getvalue())
        self.check.assert_not_awaited()

    async def test_private_confirmation_rechecks_identity_and_clears_output(self):
        with patch("builtins.input", return_value="PRIVATE"), patch("IPython.display.clear_output") as clear, contextlib.redirect_stdout(io.StringIO()) as output:
            await self.ns["show_pairing"]()
        self.check.assert_awaited_once_with(self.state["public"], self.state["token"], self.state["epoch"])
        self.assertIn(self.ns["pairing_code"](), output.getvalue())
        self.sleep.assert_awaited_once_with(45)
        clear.assert_called_once_with(wait=False)

    async def test_failed_identity_check_never_displays_secret(self):
        self.check.side_effect = RuntimeError("wrong server")
        with patch("builtins.input", return_value="PRIVATE"), contextlib.redirect_stdout(io.StringIO()) as output:
            with self.assertRaises(RuntimeError):
                await self.ns["show_pairing"]()
        self.assertNotIn(self.state["token"], output.getvalue())

    async def test_interrupt_clears_output(self):
        self.sleep.side_effect = asyncio.CancelledError
        with patch("builtins.input", return_value="PRIVATE"), patch("IPython.display.clear_output") as clear, contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(asyncio.CancelledError):
                await self.ns["show_pairing"]()
        clear.assert_called_once_with(wait=False)


    async def test_quick_button_only_one_time_fragment_no_long_lived_secret(self):
        grant={"api":2,"base":BASE,"source":source_hash(),"hostGroupId":"fixture",
               "epoch":self.state["epoch"],"origin":self.state["public"],"code":"a"*64,"expiresIn":60}
        self.ns["quick_grant"]=AsyncMock(return_value=grant)
        self.ns["asyncio"].create_task.side_effect=lambda c:c.close()
        with patch.dict(os.environ,{"COLAB_PAIRING_PRIVATE":"0"}), patch("builtins.input",return_value="PRIVATE"), patch("IPython.display.display") as display:
            await self.ns["show_quick_pairing"]()
        self.check.assert_awaited_once_with(self.state["public"],self.state["token"],self.state["epoch"])
        html=display.call_args.args[0].data
        self.assertIn("اتصل بالتطبيق",html)
        self.assertNotIn(self.state["token"],html)
        import re,html as html_module
        uri=html_module.unescape(re.search(r'href="([^"]+)"',html).group(1))
        parsed=urlparse(uri);self.assertEqual((parsed.scheme,parsed.netloc,parsed.query),("colabsuper","pair",""))
        self.assertEqual(parse_qs(parsed.fragment)["code"],[grant["code"]])
        self.assertEqual(parse_qs(parsed.fragment)["origin"],[grant["origin"]])

    async def test_quick_decline_displays_no_grant(self):
        self.ns["quick_grant"]=AsyncMock()
        with patch.dict(os.environ,{"COLAB_PAIRING_PRIVATE":"0"}), patch("builtins.input",return_value=""), patch("IPython.display.display") as display:
            await self.ns["show_quick_pairing"]()
        display.assert_not_called();self.ns["quick_grant"].assert_not_awaited();self.check.assert_not_awaited()


class NativePairingConfiguration(unittest.TestCase):
    def test_ios_config_preserves_other_settings_and_registers_exact_scheme(self):
        import tempfile,plistlib,shutil
        from tools.configure_mobile import ios
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);runner=root/"ios/Runner";runner.mkdir(parents=True);(root/"native").mkdir()
            shutil.copyfile("native/AppDelegate.swift",root/"native/AppDelegate.swift")
            info=runner/"Info.plist";info.write_bytes(plistlib.dumps({"ExistingSetting":"keep","CFBundleURLTypes":[{"CFBundleURLName":"existing","CFBundleURLSchemes":["existing"]}]}))
            ios(root);ios(root)
            data=plistlib.loads(info.read_bytes());self.assertEqual(data["ExistingSetting"],"keep")
            self.assertTrue(data["FlutterDeepLinkingEnabled"])
            self.assertEqual([row for row in data["CFBundleURLTypes"] if "colabsuper" in row["CFBundleURLSchemes"]],
                             [{"CFBundleURLName":"com.colabsuper.pairing","CFBundleURLSchemes":["colabsuper"]}])
            self.assertIn({"CFBundleURLName":"existing","CFBundleURLSchemes":["existing"]},data["CFBundleURLTypes"])

    def test_android_pairs_only_exact_scheme_and_host(self):
        from xml.etree import ElementTree as ET
        key="{http://schemas.android.com/apk/res/android}"
        root=ET.parse("android/app/src/main/AndroidManifest.xml").getroot()
        activity=root.find("application/activity")
        entries=[e for e in activity.findall("intent-filter/data") if e.get(key+"scheme")=="colabsuper"]
        self.assertEqual(len(entries),1);self.assertEqual(entries[0].get(key+"host"),"pair")
        self.assertEqual(root.find("application").get(key+"usesCleartextTraffic"),"false")

    def test_ios_notebook_return_dismisses_only_tracked_safari(self):
        swift=Path("native/AppDelegate.swift").read_text()
        app=Path("lib/app/app.dart").read_text()
        self.assertIn("private weak var notebookSafari: SFSafariViewController?",swift)
        self.assertIn("let safari = self.notebookSafari, safari.presentingViewController != nil",swift)
        self.assertIn("self.notebookSafari = nil",swift)
        self.assertIn("safari.dismiss(animated: true) { reply(true) }",swift)
        self.assertIn("SFSafariViewController(url: url)",swift)
        self.assertNotIn("UIApplication.shared.open(",swift)
        self.assertLess(app.index("NotebookGrant.parseLink(raw)"),app.index("BrowserBridge.call('dismissNotebookSafari', '')"))
        self.assertLess(app.index("BrowserBridge.call('dismissNotebookSafari', '')"),app.index("await showDialog<bool>"))


class OptionalEngineSetup(unittest.IsolatedAsyncioTestCase):
    async def test_requires_stopped_server_and_explicit_install(self):
        import ast, asyncio, os, runpy, tempfile
        from unittest.mock import Mock, patch
        source=Path("tools/notebooks/run.py.txt").read_text()
        node=next(n for n in ast.parse(source).body if isinstance(n,ast.AsyncFunctionDef) and n.name=="prepare_model_engine")
        with tempfile.TemporaryDirectory() as d, patch.dict(os.environ,{},clear=True):
            state={"process":Mock(poll=Mock(return_value=None))}
            verify=Mock()
            ns={"S":state,"root":Path(d),"source_check":verify,"os":os,"asyncio":asyncio,"time":__import__("time")}
            exec(compile(ast.Module(body=[node],type_ignores=[]),"<engine-cell>","exec"),ns)
            with patch("builtins.input",return_value="INSTALL") as confirm, patch.object(runpy,"run_path") as load:
                await ns["prepare_model_engine"]()
                confirm.assert_not_called();load.assert_not_called();verify.assert_not_called()
            state["process"]=None
            with patch("builtins.input",return_value="NO"),patch.object(runpy,"run_path") as load:
                await ns["prepare_model_engine"]()
                load.assert_not_called();verify.assert_not_called()
            installer=Mock(return_value={"COLAB_LLAMA_BIN":"/fixture/bin","COLAB_LLAMA_SHA256":"dummy","LD_LIBRARY_PATH":"/fixture/lib"})
            with patch("builtins.input",return_value="INSTALL"),patch.object(runpy,"run_path",return_value={"prepare":installer}):
                await ns["prepare_model_engine"]()
                verify.assert_called_once()
                installer.assert_called_once_with(Path(d)/"model-engine",mode="cuda")
                self.assertEqual(os.environ["COLAB_LLAMA_BIN"],"/fixture/bin")
            with patch("builtins.input") as confirm,patch.object(runpy,"run_path") as load:
                await ns["prepare_model_engine"]()
                confirm.assert_not_called();load.assert_not_called()

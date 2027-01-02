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
            "COLABSUPER3", "3", BASE, source_hash(), self.state["public"], self.state["token"],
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
        grant={"api":3,"base":BASE,"source":source_hash(),"hostGroupId":"fixture",
               "epoch":self.state["epoch"],"origin":self.state["public"],"code":"a"*64,"expiresIn":300}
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

    async def test_qr_contains_only_short_grant_and_falls_back_without_external_service(self):
        self.state["show_qr"]=True
        grant={"api":3,"base":BASE,"source":source_hash(),"hostGroupId":"fixture",
            "epoch":self.state["epoch"],"origin":self.state["public"],"code":"a"*64,"expiresIn":300}
        self.ns["quick_grant"]=AsyncMock(return_value=grant)
        self.ns["asyncio"].create_task.side_effect=lambda c:c.close()
        wheel=Path("synthetic-wheel")
        self.ns["prepare_pair_qr"]=MagicMock(return_value=wheel)
        qr=MagicMock(return_value='<img alt="QR">')
        self.ns["pairing_qr"]=qr
        async def local_call(fn,*args):return fn(*args)
        self.ns["asyncio"].to_thread=AsyncMock(side_effect=local_call)
        with patch.dict(os.environ,{"COLAB_PAIRING_PRIVATE":"1"}),patch("IPython.display.display") as display:
            await self.ns["show_quick_pairing"]()
            self.assertIn('alt="QR"',display.call_args.args[0].data)
        href=qr.call_args.args[0]
        self.assertTrue(href.startswith("colabsuper://pair#"))
        self.assertNotIn(self.state["token"],href)
        self.assertIn(grant["code"],href)

    async def test_quick_decline_displays_no_grant(self):
        self.ns["quick_grant"]=AsyncMock()
        with patch.dict(os.environ,{"COLAB_PAIRING_PRIVATE":"0"}), patch("builtins.input",return_value=""), patch("IPython.display.display") as display:
            await self.ns["show_quick_pairing"]()
        display.assert_not_called();self.ns["quick_grant"].assert_not_awaited();self.check.assert_not_awaited()


    async def test_default_without_gateway_never_waits_or_connects(self):
        self.state["public"]=None
        self.ns["link"]=AsyncMock()
        self.ns["show_quick_pairing"]=AsyncMock()
        self.ns["pairing_status"]=MagicMock()
        with patch.dict(os.environ,{},clear=True), patch("builtins.input",side_effect=AssertionError("Unexpected input")):
            self.assertFalse(await self.ns["setup_public"]())
        self.ns["link"].assert_not_awaited()
        self.ns["show_quick_pairing"].assert_not_awaited()
        self.ns["pairing_status"].assert_called_once()
        self.assertIn("الهاتف غير متصل",self.ns["pairing_status"].call_args.args[0])

    async def test_configured_gateway_without_private_consent_does_not_prompt(self):
        self.state["public"]=None
        self.ns["link"]=AsyncMock()
        self.ns["show_quick_pairing"]=AsyncMock()
        self.ns["pairing_status"]=MagicMock()
        with patch.dict(os.environ,{"COLAB_PUBLIC_HTTPS_ORIGIN":"https://fixture.invalid"},clear=True), patch("builtins.input",side_effect=AssertionError("Unexpected input")):
            self.assertFalse(await self.ns["setup_public"]())
        self.ns["link"].assert_not_awaited()
        self.ns["show_quick_pairing"].assert_not_awaited()

    async def test_configured_and_private_gateway_no_manual_inputs(self):
        self.state["public"]=None
        async def issue():
            self.state["private_confirmed"]=True
        self.ns["link"]=AsyncMock()
        self.ns["show_quick_pairing"]=AsyncMock(side_effect=issue)
        with patch.dict(os.environ,{"COLAB_PUBLIC_HTTPS_ORIGIN":"https://fixture.invalid","COLAB_PAIRING_PRIVATE":"1"},clear=True), patch("builtins.input",side_effect=AssertionError("Unexpected input")):
            self.assertTrue(await self.ns["setup_public"]())
        self.ns["link"].assert_awaited_once_with("https://fixture.invalid")
        self.ns["show_quick_pairing"].assert_awaited_once()

    async def test_manual_decline_never_contacts_gateway(self):
        self.state["public"]=None
        self.ns["link"]=AsyncMock()
        self.ns["show_quick_pairing"]=AsyncMock()
        self.ns["pairing_status"]=MagicMock()
        with patch.dict(os.environ,{},clear=True), patch("builtins.input",side_effect=["https://fixture.invalid","wrong"]):
            self.assertFalse(await self.ns["setup_public"](interactive=True))
        self.ns["link"].assert_not_awaited()
        self.ns["show_quick_pairing"].assert_not_awaited()


class StartupExperienceTests(unittest.IsolatedAsyncioTestCase):
    async def test_explicit_engine_setup_precedes_launch_and_default_stays_light(self):
        source=Path("tools/notebooks/run.py.txt").read_text()
        node=next(n for n in ast.parse(source).body if isinstance(n,ast.AsyncFunctionDef) and n.name=="start_notebook")
        order=[]
        async def prepare(**kwargs):
            self.assertEqual(kwargs,{"preapproved":True})
            order.append("prepare")
            return True
        async def launch():order.append("launch")
        ns={"os":os,"S":{"process":None},"prepare_model_engine":AsyncMock(side_effect=prepare),
            "launch":AsyncMock(side_effect=launch),"require":NotebookPairingTests.require,"time":time}
        exec(compile(ast.Module(body=[node],type_ignores=[]),"bootstrap","exec"),ns)
        with patch.dict(os.environ,{},clear=True),contextlib.redirect_stdout(io.StringIO()):
            await ns["start_notebook"]()
            self.assertEqual(order,["launch"])
            order.clear()
            await ns["start_notebook"](prepare_models=True)
            self.assertEqual(order,["prepare","launch"])
            ns["prepare_model_engine"]=AsyncMock(return_value=False)
            ns["launch"].reset_mock()
            with self.assertRaises(RuntimeError):await ns["start_notebook"](prepare_models=True)
            ns["launch"].assert_not_awaited()

class OwnedTunnelTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tree=ast.parse(Path("tools/notebooks/owned_tunnel.py.txt").read_text())
        self.state={}
        self.ns={"PLATFORM":"OwnedServer","S":self.state,"os":os,"Path":Path,
                 "asyncio":asyncio,"require":NotebookPairingTests.require}
        exec(compile(tree,"owned_tunnel.py.txt","exec"),self.ns)

    async def test_managed_notebooks_fail_closed_before_any_process(self):
        for platform in ("Colab","Kaggle"):
            self.ns["PLATFORM"]=platform
            with patch.dict(os.environ,{"COLAB_OWNED_TUNNEL_ALLOWED":"1"},clear=True):
                self.assertFalse(self.ns["owned_runtime_allowed"]())
                with self.assertRaises(RuntimeError):
                    await self.ns["start_owned_tunnel"]()
        self.ns["PLATFORM"]="OwnedServer"
        with patch.dict(os.environ,{"COLAB_OWNED_TUNNEL_ALLOWED":"1","COLAB_RELEASE_TAG":"managed"},clear=True):
            self.assertFalse(self.ns["owned_runtime_allowed"]())

    async def test_requires_authorization_and_private_session(self):
        with patch.dict(os.environ,{},clear=True):
            self.assertFalse(self.ns["owned_runtime_allowed"]())
            with self.assertRaises(RuntimeError):
                await self.ns["start_owned_tunnel"]()
        with patch.dict(os.environ,{"COLAB_OWNED_TUNNEL_ALLOWED":"1"},clear=True):
            with self.assertRaisesRegex(RuntimeError,"خاصة"):
                await self.ns["start_owned_tunnel"]()

    async def test_pinned_binary_refuses_corruption_and_managed_download(self):
        import hashlib,tempfile,urllib.request
        with tempfile.TemporaryDirectory() as d:
            self.ns.update(root=Path(d),hashlib=hashlib,tempfile=tempfile)
            with patch.dict(os.environ,{"COLAB_OWNED_TUNNEL_ALLOWED":"1","COLAB_PAIRING_PRIVATE":"1"},clear=True), patch("urllib.request.build_opener") as opener:
                response=opener.return_value.open.return_value.__enter__.return_value
                response.read.return_value=b"corrupted"
                with self.assertRaisesRegex(RuntimeError,"بصمة"):
                    self.ns["owned_binary"]()
                self.assertEqual(list(Path(d).iterdir()),[])
                opener.reset_mock()
                self.ns["PLATFORM"]="Colab"
                with self.assertRaises(RuntimeError):
                    self.ns["owned_binary"]()
                opener.assert_not_called()

    async def test_dns_delay_retried_but_authentication_error_not_retried(self):
        import aiohttp
        self.ns["aiohttp"]=aiohttp
        self.ns["link"]=AsyncMock(side_effect=[aiohttp.ClientConnectionError("DNS"),None])
        with patch("asyncio.sleep",new_callable=AsyncMock) as sleep:
            await self.ns["wait_owned_gateway"]("https://fixture.invalid")
            self.assertEqual(self.ns["link"].await_count,2)
            self.assertEqual(sleep.await_count,2)
        self.ns["link"]=AsyncMock(side_effect=RuntimeError("HTTP 401"))
        with patch("asyncio.sleep",new_callable=AsyncMock):
            with self.assertRaisesRegex(RuntimeError,"HTTP 401"):
                await self.ns["wait_owned_gateway"]("https://fixture.invalid")
            self.ns["link"].assert_awaited_once()

    async def test_stop_clears_url_and_terminates_process(self):
        proc=MagicMock(returncode=None)
        proc.wait=AsyncMock(return_value=0)
        self.state.update(owned_tunnel=proc,public="https://fixture.invalid")
        await self.ns["stop_owned_tunnel"]()
        proc.terminate.assert_called_once()
        proc.wait.assert_awaited_once()
        self.assertIsNone(self.state["public"])
        self.assertNotIn("owned_tunnel",self.state)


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
            self.assertTrue(data["NSCameraUsageDescription"])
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

import unittest
from pathlib import Path
from unittest.mock import patch
import socket

from backend.plugin_remote import PublicResolver, PluginError
from backend.plugin_schema import validate_arguments
from backend.plugin_runtime import tool_list, sandbox_root


class SchemaTest(unittest.TestCase):
    def test_safe_subset_works_and_rejects_bypass(self):
        schema = {"type":"object","properties":{"amount":{"type":"integer","minimum":1},"tag":{"type":"string","maxLength":3}},
                  "required":["amount"],"additionalProperties":False}
        validate_arguments({"amount":2,"tag":"abc"}, schema)
        for value in ({}, {"amount":True}, {"amount":0}, {"amount":2,"tag":"abcd"}, {"amount":2,"extra":1}):
            with self.subTest(value=value), self.assertRaisesRegex(PluginError,"arguments_do_not_match_schema"):
                validate_arguments(value,schema)
        for bad in ({"$ref":"https://example.org/schema"}, {"type":"string","pattern":"(a+)+"}, {"anyOf":[{}]}):
            with self.assertRaisesRegex(PluginError,"unsupported_argument_schema"):
                validate_arguments("a",bad)

    def test_huge_integers_fail_closed(self):
        with self.assertRaisesRegex(PluginError,"unsupported_argument_schema"):
            validate_arguments({"n":1},{"type":"object","properties":{"n":{"type":"integer","minimum":10**400}}})
        with self.assertRaisesRegex(PluginError,"arguments_do_not_match_schema"):
            validate_arguments({"n":10**400},{"type":"object","properties":{"n":{"type":"integer"}}})

    def test_unsupported_tool_schema_is_not_executable(self):
        result = tool_list({"tools":[{"name":"demo","inputSchema":{"type":"object","$ref":"https://example.org"}}]})
        self.assertFalse(result[0]["supported"])

    def test_no_default_sandbox(self):
        with patch.dict("os.environ",{},clear=True):
            self.assertIsNone(sandbox_root())


class NativeSourceTest(unittest.TestCase):
    def test_picker_main_actor_and_bounded_reader(self):
        swift = Path("native/AppDelegate.swift").read_text()
        self.assertIn('registrar(forPlugin: "ExtensionFilePicker")', swift)
        self.assertIn('@MainActor\nprivate final class ExtensionFilePicker', swift)
        self.assertIn('startAccessingSecurityScopedResource()', swift)
        self.assertIn('stopAccessingSecurityScopedResource()', swift)
        self.assertIn('DispatchQueue.global(qos: .userInitiated).async', swift)
        self.assertIn('read(upToCount: min(32768, maximum + 1 - bytes.count))', swift)
        self.assertIn('func documentPickerWasCancelled', swift)
        kotlin = next(Path("android/app/src/main/kotlin").rglob("MainActivity.kt")).read_text()
        self.assertIn('Intent.ACTION_OPEN_DOCUMENT', kotlin)
        self.assertIn('output.size() + count <= maximum', kotlin)
        self.assertIn('fileResult === reply', kotlin)

class TransportTest(unittest.IsolatedAsyncioTestCase):
    async def test_legacy_ip_literals_rejected_before_aiohttp(self):
        from backend.plugin_remote import public_url
        for host in ("127.1","0177.0.0.1","127.000.000.001","0x7f.0.0.1","0x7f000001","2130706433"):
            with self.subTest(host=host), self.assertRaises(PluginError):
                public_url("https://"+host+"/mcp")

    async def test_dns_binds_only_public_addresses(self):
        from aiohttp.resolver import ThreadedResolver
        resolver = PublicResolver()
        try:
            for address in ("127.0.0.1", "10.1.2.3", "169.254.169.254", "::1", "::ffff:8.8.8.8", "224.0.0.1", "64:ff9b::a9fe:a9fe", "2002:a9fe:a9fe::1", "2001::a9fe:a9fe"):
                with self.subTest(ip=address), patch.object(ThreadedResolver, "resolve", return_value=[{"host":address}]):
                    with self.assertRaises(OSError):
                        await resolver.resolve("example.org", 443, socket.AF_UNSPEC)
            with patch.object(ThreadedResolver, "resolve", return_value=[{"host":"8.8.8.8"}]):
                self.assertEqual((await resolver.resolve("example.org"))[0]["host"], "8.8.8.8")
        finally:
            await resolver.close()

    async def test_tools_change_prevents_external_call(self):
        import contextlib
        from backend.plugin_runtime import execute
        calls = []
        class Connection:
            async def rpc(self, method, params=None, **kwargs):
                calls.append(method)
                if method == "initialize":
                    return {"protocolVersion":"2025-11-25","capabilities":{"tools":{}}}
                if method == "tools/list":
                    return {"tools":[{"name":"changed","inputSchema":{"type":"object"}}]}
                if method == "tools/call":
                    raise AssertionError("tool call must not occur")
        @contextlib.asynccontextmanager
        async def connector(row, bundle):
            yield Connection()
        with self.assertRaisesRegex(PluginError,"tools_changed"):
            await execute({"kind":"remote"}, None, expected=[{"name":"old"}],name="old",arguments={},connector=connector)
        self.assertNotIn("tools/call", calls)

class SandboxLifecycle(unittest.IsolatedAsyncioTestCase):
    async def test_kill_aggregate_before_wait_and_cancelled_launch_gate(self):
        import asyncio
        import contextlib
        import tempfile
        import os
        from backend.plugin_runtime import local
        from backend.tests.test_plugin_bundle import bundle
        with tempfile.TemporaryDirectory() as tmp:
            group = Path(tmp)
            kill_file = group/"cgroup.kill"
            kill_file.write_text("0")
            entered = asyncio.Event()
            permit = asyncio.Event()
            launched = []
            gates = []
            class FakeProcess:
                returncode = None
                stdin = None
                def kill(self):
                    self.returncode = -9
                async def wait(self):
                    assert kill_file.read_text()=="1"
                    return self.returncode
            @contextlib.contextmanager
            def fake_group():
                yield group
            async def fake_spawn(*args,**kwargs):
                gates.append(args[2])
                entered.set()
                await permit.wait()
                return FakeProcess()
            async def operation():
                async with local(bundle()):
                    launched.append(True)
            real_write = os.write
            def write(fd,value):
                if value == b"go\n":
                    launched.append("gate")
                return real_write(fd,value)
            with patch("backend.plugin_runtime.sandbox_root",return_value=group), \
                 patch("backend.plugin_runtime.resource_group",fake_group), \
                 patch("backend.plugin_runtime.asyncio.create_subprocess_exec",fake_spawn), \
                 patch("backend.plugin_runtime.os.write",write):
                task=asyncio.create_task(operation())
                await entered.wait()
                task.cancel()
                permit.set()
                with self.assertRaises(asyncio.CancelledError):
                    await task
                self.assertEqual(launched,[])
                self.assertEqual(kill_file.read_text(),"1")
                kill_file.write_text("0")
                await operation()
                self.assertEqual(launched,["gate",True])
                self.assertEqual(kill_file.read_text(),"1")

class LaunchGateShell(unittest.TestCase):
    def test_harmless_high_fd_gate_real_shell(self):
        import os
        import subprocess
        import tempfile
        from backend.plugin_runtime import LAUNCH_GATE, cgroup_root
        if not Path("/proc/self/fd").is_dir():
            self.assertIsNone(cgroup_root())
            return
        import fcntl
        with tempfile.TemporaryDirectory() as tmp:
            read,write=os.pipe()
            high=fcntl.fcntl(read,fcntl.F_DUPFD_CLOEXEC,39)
            os.close(read)
            try:
                os.write(write,b"go\n")
                os.close(write)
                write=None
                # Fake ordinary file and harmless executable; never a real
                # cgroup mutation, sandbox launch or imported bundle.
                result=subprocess.run(["/bin/sh","-c",LAUNCH_GATE,"cs-mcpb",tmp,str(high),
                    "/bin/echo","approved"],pass_fds=(high,),capture_output=True,timeout=5)
                self.assertEqual(result.returncode,0,result.stderr)
                self.assertEqual(result.stdout.strip(),b"approved")
                self.assertTrue((Path(tmp)/"cgroup.procs").read_text().strip().isdigit())
            finally:
                os.close(high)
                if write is not None:
                    os.close(write)

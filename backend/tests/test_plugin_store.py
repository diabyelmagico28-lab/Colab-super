import base64
import hashlib
import unittest

from aiohttp.test_utils import TestClient, TestServer
from backend.contract import source_hash
from backend.plugin_remote import PluginError, public_url
from backend.plugin_store import PluginStore
from backend.server import create_app
from backend.tests.test_plugin_bundle import bundle

KEY = "a" * 64
OTHER = "b" * 64
TOOLS = [{"name": "example", "description": "test", "inputSchema":{"type":"object"}}]


class StoreTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.calls = []
        async def run(row, data, **kw):
            self.calls.append(kw)
            return {"content":[{"type":"text","text":"test"}]} if kw else TOOLS
        self.store = PluginStore("host", "epoch", runner=run)

    async def asyncTearDown(self):
        self.store.close()

    async def act(self, action, key=KEY, **data):
        if data.get("id") or data.get("replace"):
            try:
                row, _ = self.store._get(self.store.namespace(key), data.get("id", data.get("replace")))
                data.setdefault("expectedDigest",row["sha256"])
                data.setdefault("expectedRevision",row["revision"])
            except PluginError:
                pass
        return await self.store.handle(dict(action=action, profileKey=key, epoch="epoch", **data))

    async def upload(self, data=None):
        data = data or bundle()
        upload = (await self.act("upload_begin", bytes=len(data), sha256=hashlib.sha256(data).hexdigest()))["upload"]
        chunk = base64.b64encode(data).decode()
        for _ in range(2):
            self.assertEqual((await self.act("upload_chunk", upload=upload, offset=0, content=chunk))["received"], len(data))
        return await self.act("upload_finish", upload=upload)

    async def install(self, remote=False):
        p = (await self.act("preview_remote", name="example", url="https://example.com/mcp")
             if remote else await self.upload())
        return (await self.act("install", ticket=p["ticket"], approval=p["preview"]["sha256"]))["extension"]

    async def test_import_confirm_enable_scopes_call_and_replay(self):
        row = await self.install()
        self.assertFalse(row["enabled"])
        self.assertEqual(self.calls, [])
        with self.assertRaisesRegex(PluginError, "approval_required"):
            await self.act("enable", id=row["id"])
        row = (await self.act("enable", id=row["id"], approval=row["sha256"]))["extension"]
        self.assertTrue(row["enabled"])
        with self.assertRaisesRegex(PluginError, "tool_permission_required"):
            await self.act("prepare_call", id=row["id"], tool="example", arguments={})
        await self.act("scopes", id=row["id"], approval=row["sha256"], tools=["example"])
        approved = await self.act("prepare_call", id=row["id"], tool="example", arguments={"hello":"world"})
        with self.assertRaisesRegex(PluginError, "call_approval_invalid"):
            await self.act("call", id=row["id"], call=approved["call"], approval="wrong")
        self.assertEqual(len(self.calls), 1)
        self.assertIn("result", await self.act("call", id=row["id"], call=approved["call"], approval=approved["approval"]))
        with self.assertRaisesRegex(PluginError, "invalid_or_expired_ticket"):
            await self.act("call", id=row["id"], call=approved["call"], approval=approved["approval"])
        self.assertEqual(len(self.calls), 2)
        await self.act("disable", id=row["id"])
        with self.assertRaisesRegex(PluginError, "extension_disabled"):
            await self.act("prepare_call", id=row["id"], tool="example", arguments={})
        await self.act("remove", id=row["id"], approval=row["sha256"])
        self.assertEqual((await self.act("list"))["extensions"], [])

    async def test_stale_revision_and_unknown_effect_barrier(self):
        row=await self.install(remote=True)
        row=(await self.act("enable",id=row["id"],approval=row["sha256"]))["extension"]
        row=(await self.act("scopes",id=row["id"],approval=row["sha256"],tools=["example"]))["extension"]
        old=row.copy()
        p=await self.act("preview_remote",name=row["name"],url="https://other.example.org/mcp")
        row=(await self.act("install",ticket=p["ticket"],approval=p["preview"]["sha256"],replace=row["id"]))["extension"]
        row=(await self.act("enable",id=row["id"],approval=row["sha256"]))["extension"]
        row=(await self.act("scopes",id=row["id"],approval=row["sha256"],tools=["example"]))["extension"]
        with self.assertRaisesRegex(PluginError,"extension_revision_changed"):
            await self.act("prepare_call",id=row["id"],tool="example",arguments={},
                           expectedDigest=old["sha256"],expectedRevision=old["revision"])
        effects=[]
        async def lost(row,bundle,**kw):
            effects.append(kw)
            raise PluginError("remote_unreachable")
        self.store.runner=lost
        for _ in range(5):
            proposal=await self.act("prepare_call",id=row["id"],tool="example",arguments={})
            await self.act("cancel_call",call=proposal["call"])
        proposal=await self.act("prepare_call",id=row["id"],tool="example",arguments={})
        self.assertEqual(proposal["destination"],"https://other.example.org/mcp")
        with self.assertRaisesRegex(PluginError,"tool_outcome_unknown"):
            await self.act("call",id=row["id"],call=proposal["call"],approval=proposal["approval"])
        again=await self.act("prepare_call",id=row["id"],tool="example",arguments={})
        self.assertEqual(again["prior"]["state"],"unknown")
        self.assertNotIn("call",again)
        self.assertEqual(len(effects),1)

    async def test_namespace_isolation_and_approval_binding(self):
        p = await self.upload()
        with self.assertRaisesRegex(PluginError, "invalid_or_expired_ticket"):
            await self.act("install", key=OTHER, ticket=p["ticket"], approval=p["preview"]["sha256"])
        with self.assertRaisesRegex(PluginError, "approval_required"):
            await self.act("install", ticket=p["ticket"], approval="a")
        row = (await self.act("install", ticket=p["ticket"], approval=p["preview"]["sha256"]))["extension"]
        self.assertEqual((await self.act("list", key=OTHER))["extensions"], [])
        with self.assertRaisesRegex(PluginError, "extension_not_found"):
            await self.act("remove", key=OTHER, id=row["id"], approval=row["sha256"])

    async def test_remote_ssrf(self):
        for url in ("http://example.com/mcp", "https://127.0.0.1/mcp",
                    "https://evil.com@169.254.169.254/mcp", "https://example.com:444/mcp",
                    "https://example.com/mcp?secret=token", "https://example.com/%2e%2e/",
                    "https://[::1]/mcp"):
            with self.subTest(url=url), self.assertRaises(PluginError):
                public_url(url)
        self.assertEqual(public_url("https://example.com/mcp"), "https://example.com/mcp")

    async def test_bad_update_does_not_remove_previous(self):
        row = await self.install()
        p = await self.act("preview_remote", name=row["name"], url="https://example.com/mcp")
        with self.assertRaisesRegex(PluginError, "update_conflict"):
            await self.act("install", ticket=p["ticket"], approval=p["preview"]["sha256"], replace=row["id"])
        self.assertEqual((await self.act("list"))["extensions"][0]["id"], row["id"])

    async def test_real_local_fail_closed_when_sandbox_unavailable(self):
        from backend.plugin_runtime import execute
        from unittest.mock import patch
        self.store.runner = execute
        row = await self.install()
        with patch("backend.plugin_runtime.sandbox_root", return_value=None):
            with self.assertRaisesRegex(PluginError, "sandbox_unavailable"):
                await self.act("enable", id=row["id"], approval=row["sha256"])
        self.assertFalse((await self.act("list"))["extensions"][0]["enabled"])


class EndpointTest(unittest.IsolatedAsyncioTestCase):
    async def test_v3_auth_and_epoch(self):
        async def probe():
            return []
        token = "test-" + "q" * 40
        app = create_app("test", token, probe=probe, providers={})
        async with TestClient(TestServer(app)) as client:
            denied = await client.post("/v1/extensions", json={"action":"list"},
                                       headers={"Authorization":"Bearer "+token})
            self.assertEqual(denied.status, 403)
            hello = await (await client.get("/v1/hello", params={"api":"3", "nonce":"0"*32})).json()
            import hmac
            scope = f"3|test|{hello['epoch']}|{source_hash()}"
            bearer = hmac.new(token.encode(), ("session|"+scope).encode(), hashlib.sha256).hexdigest()
            headers = {"Authorization":"Bearer "+bearer}
            response = await client.post("/v1/extensions", json={
                "action":"list", "profileKey":KEY, "epoch":hello["epoch"]}, headers=headers)
            self.assertEqual(response.status, 200)
            self.assertEqual((await response.json())["extensions"], [])
            response = await client.post("/v1/extensions", json={"action":"list","profileKey":KEY,"epoch":"wrong"}, headers=headers)
            self.assertEqual((await response.json())["error"], "runtime_changed")

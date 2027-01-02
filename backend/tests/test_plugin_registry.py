import hashlib
import unittest

from backend.plugin_registry import catalog, make_template
from backend.plugin_bundle import inspect_bundle


def entry(remote=None, packages=None, status="active"):
    return {"server":{"name":"com.example/tool","description":"a useful tool","version":"1.2.0",
                      "remotes":remote or [],"packages":packages or []},
            "_meta":{"io.modelcontextprotocol.registry/official":{"status":status,"isLatest":True}}}


class RegistryTests(unittest.TestCase):
    def test_only_active_supported_transports_are_selectable(self):
        raw = {"servers":[
            entry(remote=[{"type":"streamable-http","url":"https://example.org/mcp"},
                          {"type":"streamable-http","url":"https://127.0.0.1/mcp"},
                          {"type":"streamable-http","url":"https://example.org/mcp","headers":[{"name":"Authorization","isRequired":True}]}]),
            entry(remote=[{"type":"streamable-http","url":"https://example.org/mcp"}],status="deleted")
        ]}
        rows = catalog(raw)
        self.assertEqual(len(rows),1)
        self.assertEqual(len(rows[0]["options"]),1)
        self.assertEqual(rows[0]["options"][0]["kind"],"remote")
        self.assertEqual(rows[0]["status"],"metadata_only")

    def test_registry_approval_labels_reject_control_characters(self):
        for version in ("1.2\nFAKE APPROVAL","1.0\u202e", "1.0\u2066", "1.0 @ other"):
            item=entry(remote=[{"type":"streamable-http","url":"https://example.org/mcp"}])
            item["server"]["version"]=version
            self.assertEqual(catalog({"servers":[item]}),[])
        item=entry(remote=[{"type":"streamable-http","url":"https://example.org/mcp"}])
        item["server"]["version"]="release-2027.01+stable"
        self.assertEqual(len(catalog({"servers":[item]})),1)

    def test_mcpb_hash_is_required_and_unsupported_packages_are_not_selectable(self):
        rows = catalog({"servers":[entry(packages=[
            {"registryType":"mcpb","identifier":"https://example.org/app.mcpb","fileSha256":"a"*64},
            {"registryType":"mcpb","identifier":"https://example.org/bad.mcpb"},
            {"registryType":"npm","identifier":"@foo/server"}
        ])]})
        self.assertEqual(len(rows[0]["options"]),1)
        self.assertEqual(rows[0]["options"][0]["sha256"],"a"*64)

    def test_factory_bundle_is_standard_and_deterministic(self):
        first = make_template("my-tool","1.0.0","word_count")
        second = make_template("my-tool","1.0.0","word_count")
        self.assertEqual(first,second)
        self.assertEqual(inspect_bundle(first)["declaredTools"],["word_count"])
        self.assertTrue(inspect_bundle(first)["runnable"])
        self.assertEqual(inspect_bundle(first)["sha256"],hashlib.sha256(first).hexdigest())

class RegistryFlow(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        import tempfile
        from pathlib import Path
        from backend.plugin_store import PluginStore
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.store=PluginStore("host","epoch",Path(self.tmp.name)/"claims.sqlite")
        self.addCleanup(self.store.close)
    async def call(self,action,owner="a"*64,**fields):
        return await self.store.handle({"epoch":"epoch","profileKey":owner,"action":action,**fields})
    async def test_registry_selection_bound_to_owner_catalog_and_hash(self):
        from unittest.mock import patch
        from backend.plugin_remote import PluginError
        data=make_template("registry-tool","1.0.0","normalize_text")
        digest=hashlib.sha256(data).hexdigest()
        raw={"servers":[entry(packages=[{"registryType":"mcpb","identifier":"https://example.org/tool.mcpb","fileSha256":digest}])]}
        with patch("backend.plugin_registry.search", return_value=(catalog(raw),None)), patch("backend.plugin_registry.download",return_value=data) as download:
            found=await self.call("registry_search",query="example")
            ticket=found["catalog"]
            with self.assertRaisesRegex(PluginError,"invalid_or_expired_ticket"):
                await self.call("registry_preview",owner="b"*64,catalog=ticket,index=0,option=0)
            with self.assertRaisesRegex(PluginError,"unsupported_catalog_option"):
                await self.call("registry_preview",catalog=ticket,index=0,option=2)
            self.assertFalse(download.called)
            preview=await self.call("registry_preview",catalog=ticket,index=0,option=0)
            self.assertTrue(download.called)
            self.assertEqual(preview["preview"]["sha256"],digest)
            self.assertEqual((await self.call("list"))["extensions"],[])
            row=(await self.call("install",ticket=preview["ticket"],approval=digest))["extension"]
            self.assertFalse(row["enabled"])
            self.assertTrue(row["origin"].startswith("registry:"))
        with patch("backend.plugin_registry.search", return_value=(catalog(raw),None)), patch("backend.plugin_registry.download",return_value=bundle_invalid()) as fake:
            found=await self.call("registry_search",query="example")
            with self.assertRaisesRegex((PluginError,ValueError),"bundle_checksum_mismatch"):
                await self.call("registry_preview",catalog=found["catalog"],index=0,option=0)
    async def test_factory_install_export_and_reimport(self):
        from pathlib import Path
        from backend.plugin_remote import PluginError
        data=await self.call("factory_preview", name="our-tool", version="1.0.0", tool="word_count")
        row=(await self.call("install",ticket=data["ticket"],approval=data["preview"]["sha256"]))["extension"]
        self.assertEqual(row["origin"],"factory")
        self.assertFalse(row["enabled"])
        with self.assertRaisesRegex(PluginError,"approval_required"):
            await self.call("export_bundle",id=row["id"],approval="wrong",expectedDigest=row["sha256"],expectedRevision=row["revision"])
        exported=await self.call("export_bundle",id=row["id"],approval=row["sha256"],expectedDigest=row["sha256"],expectedRevision=row["revision"])
        self.assertEqual(hashlib.sha256((Path(exported["folder"])/exported["name"]).read_bytes()).hexdigest(),row["sha256"])
        again=await self.call("server_preview",name=exported["name"])
        self.assertEqual(again["preview"]["sha256"],row["sha256"])
        self.assertEqual((await self.call("server_files",owner="b"*64))["files"],[])
        with self.assertRaisesRegex(PluginError,"invalid_factory_template"):
            await self.call("factory_preview",name="../bad",version="1.0.0",tool="word_count")


def bundle_invalid():
    return make_template("different","1.0.0","word_count")

class FactoryProtocol(unittest.TestCase):
    def test_generated_python_tool_real_protocol_fixture(self):
        import subprocess
        import sys
        import io
        import zipfile
        import json
        data=make_template("real-tool","1.0.0","word_count")
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            generated=archive.read("server/main.py").decode()
        messages=[
            {"jsonrpc":"2.0","id":1,"method":"initialize"},
            {"jsonrpc":"2.0","method":"notifications/initialized"},
            {"jsonrpc":"2.0","id":2,"method":"tools/list"},
            {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"word_count","arguments":{"text":"one two three"}}},
        ]
        # Only our own fixed template, not any imported or external bundle.
        result=subprocess.run([sys.executable,"-I","-c",generated],
            input="\n".join(json.dumps(x) for x in messages)+"\n",text=True,
            capture_output=True,env={},timeout=5,check=True)
        replies=[json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual([r["id"] for r in replies],[1,2,3])
        self.assertEqual(replies[-1]["result"]["content"][0]["text"],"3")


class DurableReceipt(unittest.IsolatedAsyncioTestCase):
    async def test_unknown_effect_survives_new_runtime(self):
        import tempfile
        from pathlib import Path
        from backend.plugin_store import PluginStore
        from backend.plugin_remote import PluginError
        from backend.tests.test_plugin_store import TOOLS
        effects=[]
        async def runner(row,bundle,**kwargs):
            if not kwargs:
                return TOOLS
            effects.append(True)
            raise PluginError("remote_unreachable")
        with tempfile.TemporaryDirectory() as tmp:
            db=Path(tmp)/"claims.sqlite"
            store=PluginStore("host","epoch1",db,runner=runner)
            async def act(action,**data):
                return await store.handle({"epoch":store.epoch,"profileKey":"a"*64,"action":action,**data})
            p=await act("preview_remote",name="demo",url="https://example.org/mcp")
            row=(await act("install",ticket=p["ticket"],approval=p["preview"]["sha256"]))["extension"]
            def identity():
                return {"id":row["id"],"expectedDigest":row["sha256"],"expectedRevision":row["revision"]}
            row=(await act("enable",approval=row["sha256"],**identity()))["extension"]
            row=(await act("scopes",approval=row["sha256"],tools=["example"],**identity()))["extension"]
            call=await act("prepare_call",tool="example",arguments={},**identity())
            with self.assertRaisesRegex(PluginError,"tool_outcome_unknown"):
                await act("call",id=row["id"],call=call["call"],approval=call["approval"])
            store.close()
            store=PluginStore("host","epoch2",db,runner=runner)
            try:
                prior=await act("prepare_call",tool="example",arguments={},**identity())
                self.assertEqual(prior["prior"]["state"],"unknown")
                self.assertNotIn("call",prior)
                self.assertEqual(len(effects),1)
            finally:
                store.close()

class CrossPublisher(unittest.IsolatedAsyncioTestCase):
    async def test_manifest_name_collision_cannot_replace_other_publisher(self):
        from backend.plugin_store import PluginStore
        from backend.plugin_remote import PluginError
        store=PluginStore("host","epoch")
        self.addCleanup(store.close)
        key="a"*64
        owner=store.namespace(key)
        bundle=make_template("shared-name","1.0.0","word_count")
        async def install(preview,**fields):
            return await store.handle({"epoch":"epoch","profileKey":key,"action":"install",
                "ticket":preview["ticket"],"approval":preview["preview"]["sha256"],**fields})
        first=store._preview_bundle(owner,bundle,"registry:example/first@1.0.0")
        row=(await install(first))["extension"]
        for origin in ("registry:example/other@2.0.0","factory","manual"):
            second=store._preview_bundle(owner,bundle,origin)
            with self.subTest(origin=origin),self.assertRaisesRegex(PluginError,"origin_conflict"):
                await install(second,replace=row["id"],expectedDigest=row["sha256"],expectedRevision=row["revision"])
            store._pending(owner,second["ticket"],"install",consume=True)
        update=store._preview_bundle(owner,make_template("shared-name","1.1.0","word_count"),"registry:example/first@1.1.0")
        replaced=(await install(update,replace=row["id"],expectedDigest=row["sha256"],expectedRevision=row["revision"]))["extension"]
        self.assertEqual(replaced["id"],row["id"])
        self.assertEqual(replaced["lineage"],"registry:example/first")


class FactoryMalformed(unittest.TestCase):
    def test_malformed_json_and_duplicate_keys_are_rejected_without_crashing(self):
        import subprocess
        import sys
        import io
        import zipfile
        import json
        data=make_template("format-tool","1.0.0","json_format")
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            generated=archive.read("server/main.py").decode()
        messages=["null","[]",'{"id":1,"id":2,"jsonrpc":"2.0","method":"tools/list"}',
                  json.dumps({"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"json_format","arguments":{"text":'{"dup":1,"dup":2}'}}}),
                  json.dumps({"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"json_format","arguments":{"text":'{"n":NaN}'}}}),
                  json.dumps({"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"json_format","arguments":{"text":'{"n":'+('9'*200)+'}'}}}),
                  json.dumps({"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"json_format","arguments":{"text":'{"n":9007199254740993.0}'}}}),
                  json.dumps({"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"json_format","arguments":{"text":'{"n":1e-9999}'}}}),
                  json.dumps({"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"json_format","arguments":{"text":'{"valid":1}'}}})]
        result=subprocess.run([sys.executable,"-I","-c",generated],
            input="\n".join(messages)+"\n",text=True,capture_output=True,env={},timeout=5,check=True)
        replies=[json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual(len(replies),9)
        self.assertTrue(all("error" in x for x in replies[:8]))
        self.assertIn("result",replies[-1])

class StoredBlobIntegrity(unittest.IsolatedAsyncioTestCase):
    async def test_corrupted_stored_blob_cannot_export_or_activate(self):
        import tempfile
        from pathlib import Path
        from backend.plugin_store import PluginStore
        from backend.plugin_remote import PluginError
        with tempfile.TemporaryDirectory() as tmp:
            store=PluginStore("host","epoch",Path(tmp)/"claims.sqlite")
            try:
                key="a"*64
                async def act(action,**fields):
                    return await store.handle({"epoch":"epoch","profileKey":key,"action":action,**fields})
                p=await act("factory_preview",name="tool",version="1.0.0",tool="word_count")
                row=(await act("install",ticket=p["ticket"],approval=p["preview"]["sha256"]))["extension"]
                with store.db:
                    store.db.execute("UPDATE extension SET content=? WHERE owner=? AND id=?",
                        (make_template("tool","2.0.0","normalize_text"),store.namespace(key),row["id"]))
                identity={"id":row["id"],"expectedDigest":row["sha256"],"expectedRevision":row["revision"],"approval":row["sha256"]}
                for action in ("export_bundle","enable"):
                    with self.assertRaisesRegex(PluginError,"bundle_checksum_mismatch"):
                        await act(action,**identity)
                self.assertEqual((await act("server_files"))["files"],[])
                disabled=(await act("disable",**identity))["extension"]
                self.assertFalse(disabled["enabled"])
                await act("remove", id=disabled["id"],expectedDigest=disabled["sha256"],
                          expectedRevision=disabled["revision"],approval=disabled["sha256"])
                self.assertEqual((await act("list"))["extensions"],[])
            finally:
                store.close()

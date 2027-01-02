import asyncio
import io
import json
import plistlib
import struct
import sqlite3
import time
import unittest
import zipfile
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from aiohttp import web
from backend.factory_build import FactoryBuild,Transport,archive_payload,sha,JOBS,ARTIFACTS
from backend.factory_build_workflow import project_files,WORKFLOW,WORKFLOW_PATH
from backend.github_workspace import blob
from backend.project_verifier import verify_archive
from backend.tests.test_project_verifier import BASE,INDEPENDENT

BUNDLE=verify_archive(BASE,INDEPENDENT,"fixture_app")
IDENTITY=dict(repo="owner/factory-lab",repoId="12",owner="2",user=3,default="main",public=True)
COMMIT="c"*40
TREE="d"*40

def _write_fixture(z, name, data):
    # The same immutable GitHub artifact must not acquire a new digest merely
    # because fixture generation crosses ZIP's two-second timestamp boundary.
    z.writestr(zipfile.ZipInfo(name, date_time=(2020, 1, 1, 0, 0, 0)), data)


def make_archive(kind,manifest,commit=COMMIT):
    _,name=ARTIFACTS[kind]
    inner=io.BytesIO()
    with zipfile.ZipFile(inner,"w") as z:
        names=["AndroidManifest.xml","classes.dex"] if kind=="apk" else ["Payload/Runner.app/Runner","Payload/Runner.app/Info.plist"]
        for n in names:
            data={"AndroidManifest.xml":b"\x03\x00\x08\x00fixture","classes.dex":b"dex\n035\x00fixture",
                  "Payload/Runner.app/Runner":b"\xcf\xfa\xed\xfe"+struct.pack("<I",0x100000c)+b"fixture",
                  "Payload/Runner.app/Info.plist":plistlib.dumps(dict(CFBundleExecutable="Runner",CFBundlePackageType="APPL"))}[n]
            _write_fixture(z,n,data)
    payload=inner.getvalue()
    outer=io.BytesIO()
    with zipfile.ZipFile(outer,"w") as z:
        _write_fixture(z,name,payload);_write_fixture(z,name+".sha256",sha(payload)+"  "+name+"\n")
        _write_fixture(z,"source-commit.txt",commit+"\n");_write_fixture(z,"source-manifest.json",json.dumps(manifest))
    data=outer.getvalue()
    return data,{"id":1 if kind=="apk" else 2,"digest":"sha256:"+sha(data),"size_in_bytes":len(data)}


class MockTransport:
    def __init__(self,session):
        self.calls=[];self.entries=[];self.refs={};self.fail_ref=False;self.run="success";self.wrong_job=False
        self.manifest=project_files(BUNDLE,"fixture_app")[1]
    async def identity(self,client):return IDENTITY
    async def request(self,client,path,method="GET",body=None,archive=False):
        self.calls.append((method,path,body))
        if path=="/git/ref/heads/main":return {"object":{"sha":"a"*40}}
        if path=="/git/blobs":
            import base64
            return {"sha":blob(base64.b64decode(body["content"]))}
        if path=="/git/trees":self.entries=body["tree"];return {"sha":TREE}
        if path=="/git/trees/"+TREE+"?recursive=1":
            dirs={"/".join(x["path"].split("/")[:i]) for x in self.entries for i in range(1,len(x["path"].split("/")))}
            return {"sha":TREE,"truncated":False,"tree":self.entries+[dict(path=p,type="tree") for p in dirs]}
        if path=="/git/commits":return {"sha":COMMIT}
        if path=="/git/refs":
            self.refs[body["ref"]]=body["sha"]
            if self.fail_ref:raise web.HTTPBadGateway()
            return {"ref":body["ref"],"object":{"sha":body["sha"]}}
        if path.startswith("/git/ref/heads/"):
            from urllib.parse import unquote
            ref="refs/heads/"+unquote(path.split("/git/ref/heads/")[1])
            if ref not in self.refs:raise web.HTTPNotFound()
            return dict(ref=ref,object=dict(sha=self.refs[ref]))
        if path.startswith("/actions/runs?"):
            branch=next(iter(self.refs)).removeprefix("refs/heads/")
            return dict(workflow_runs=[dict(id=7,head_sha=COMMIT,head_branch=branch,path=WORKFLOW_PATH,
                repository=dict(id=12),event="push",run_attempt=1,status="completed",conclusion=self.run)])
        if path=="/actions/runs/7/jobs?per_page=50":
            return dict(total_count=3,jobs=[dict(name=k,head_sha=COMMIT,conclusion="success",
                steps=[dict(name=n,conclusion="success") for n in sorted(v) if not(self.wrong_job and n=="Run independent acceptance tests")]) for k,v in JOBS.items()])
        if path=="/actions/runs/7/artifacts?per_page=50":
            return dict(total_count=2,artifacts=[dict(**make_archive(k,self.manifest)[1],name=v[0],expired=False) for k,v in ARTIFACTS.items()])
        if path.startswith("/actions/artifacts/") and archive:
            return make_archive("apk" if "/1/" in path else "ipa",self.manifest)[0]
        raise AssertionError(path)


class FactoryTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.db=sqlite3.connect(":memory:");self.addCleanup(self.db.close)
        agent=SimpleNamespace(scope="scope",review=SimpleNamespace(project="P"),jobs=SimpleNamespace(pool=SimpleNamespace(epoch="e")))
        builder=SimpleNamespace(_pin=AsyncMock(),agent=agent)
        verifier=SimpleNamespace(agent=agent,builder=builder,db=self.db,_lookup=lambda _:dict(status="prepared",revision=3,epoch="e",bundle=BUNDLE),
                                 _source=AsyncMock(return_value=({"name":"fixture_app"},{})))
        session=SimpleNamespace(workspace=SimpleNamespace(key="ws",repo="owner/factory-lab",tokens={"contents":"token"}),access="fixture",revoking=False)
        accounts=SimpleNamespace(prune=lambda:None,sessions={"session":session})
        self.transport=MockTransport(session)
        self.f=FactoryBuild(verifier,accounts,transport=lambda _:self.transport)
        self.addAsyncCleanup(self.f.close)
        self.key="a"*32
    async def call(self,op,**d):
        return await self.f.handle(dict(op=op,project="P",epoch="e",**d),None)
    async def preview(self):
        return await self.call("preview",id=self.key,verification="b"*32,verificationRevision=3,workspace="ws")
    async def start(self,p):
        r=await self.call("start",id=self.key,revision=p["revision"],approval=p["approval"],publish=True,build=True)
        self.assertFalse(r["published"])
        await asyncio.gather(*self.f.tasks.values())
    async def test_approval_branch_verified_artifacts(self):
        p=await self.preview();self.assertEqual(p["status"],"preview")
        self.assertFalse(p["verified"]);self.assertFalse(p["built"]);self.assertEqual(self.transport.calls,[])
        with self.assertRaises(web.HTTPConflict):
            await self.call("start",id=self.key,revision=p["revision"],approval=p["approval"],publish=False,build=True)
        await self.start(p)
        r=await self.call("status",id=self.key)
        self.assertTrue(r["published"]);self.assertTrue(r["verified"]);self.assertFalse(r["built"])
        self.assertEqual(len(self.transport.refs),1)
        self.assertRegex(next(iter(self.transport.refs)),r"^refs/heads/factory/run-[0-9a-f]{32}$")
        a=await self.call("artifact",id=self.key,kind="apk",offset=0);self.assertFalse(a["built"])
        b=await self.call("artifact",id=self.key,kind="ipa",offset=0);self.assertTrue(b["built"])
        self.assertEqual(set(b["payloads"]),{"apk","ipa"})
        with self.assertRaises(web.HTTPConflict):await self.start(p)
    async def test_uncertain_ref_reconciled_without_repeat_write(self):
        self.transport.fail_ref=True;p=await self.preview();await self.start(p)
        self.assertEqual(self.f.lookup(self.key)["status"],"ref_uncertain")
        r=await self.call("status",id=self.key)
        self.assertEqual(r["status"],"artifacts_pending")
        self.assertEqual(sum(x[1]=="/git/refs" for x in self.transport.calls),1)
    async def test_verified_public_chunk_receipt_revalidates_and_revocation_denies(self):
        self.transport.identity=AsyncMock(wraps=self.transport.identity)
        await self.start(await self.preview())
        await self.call("status",id=self.key)
        first=await self.call("artifact",id=self.key,kind="apk",offset=0)
        before=self.transport.identity.await_count
        again=await self.call("artifact",id=self.key,kind="apk",offset=0)
        self.assertEqual(first["chunk"],again["chunk"])
        self.assertEqual(self.transport.identity.await_count,before)
        session=next(iter(self.f.accounts.sessions.values()))
        session.revoking=True
        with self.assertRaises(web.HTTPForbidden):
            await self.call("artifact",id=self.key,kind="apk",offset=0)
        session.revoking=False
        auth=self.f.cache_auth
        self.f.cache_auth=(*auth[:4],time.monotonic()-1)
        await self.call("artifact",id=self.key,kind="apk",offset=0)
        self.assertGreater(self.transport.identity.await_count,before)

    async def test_failed_workflow_never_builds(self):
        self.transport.run="failure";await self.start(await self.preview())
        r=await self.call("status",id=self.key)
        self.assertEqual(r["status"],"failed");self.assertFalse(r["verified"]);self.assertFalse(r["built"])
        with self.assertRaises(web.HTTPConflict):await self.call("artifact",id=self.key,kind="apk",offset=0)
    async def test_missing_independent_step_refuses_success(self):
        self.transport.wrong_job=True;await self.start(await self.preview())
        with self.assertRaises(web.HTTPConflict):await self.call("status",id=self.key)
        self.assertFalse(self.f.public(self.f.lookup(self.key),dict(project="P",epoch="e"))["verified"])
    async def test_wrong_source_revision_and_approval(self):
        with self.assertRaises(web.HTTPConflict):await self.call("preview",id=self.key,verification="b"*32,verificationRevision=2,workspace="ws")
        p=await self.preview()
        with self.assertRaises(web.HTTPConflict):
            await self.call("start",id=self.key,revision=p["revision"],approval="wrong",publish=True,build=True)
        self.assertEqual(self.transport.calls,[])
    async def test_private_or_primary_refused_before_write(self):
        for repo in ("diabyelmagico28-lab/Colab-super","owner/private"):
            info={"id":12,"owner":{"id":2},"full_name":repo,"private":True,"visibility":"private","archived":False,"permissions":{"push":True}}
            w=SimpleNamespace(repo=repo,base="/repos/"+repo,number="12",owner="2",installation=1,page=1,tokens={"contents":"fixture"},identify=AsyncMock())
            s=SimpleNamespace(workspace=w,access="fixture",revoking=False,expiry=time.monotonic()+100,user=3,
                              identity=AsyncMock(),permitted=AsyncMock(),get=AsyncMock(return_value=info))
            with self.assertRaises(web.HTTPConflict):await Transport(s).identity(None)


class ArtifactTests(unittest.TestCase):
    def test_fixture_digest_stable_across_listing_and_download(self):
        manifest=project_files(BUNDLE,"fixture_app")[1]
        for kind in ARTIFACTS:
            with patch("zipfile.time.localtime",return_value=(2027,1,2,0,0,0,5,2,0)):
                listed,meta=make_archive(kind,manifest)
            with patch("zipfile.time.localtime",return_value=(2027,1,2,0,0,4,5,2,0)):
                downloaded,actual=make_archive(kind,manifest)
            self.assertEqual(meta,actual)
            self.assertEqual(listed,downloaded)
            self.assertTrue(archive_payload(downloaded,kind,meta,dict(commit=COMMIT,manifest=manifest)))

    def test_manifest_workflow_and_corruption(self):
        files,m=project_files(BUNDLE,"fixture_app")
        self.assertEqual(len(files),7);self.assertEqual(files[WORKFLOW_PATH],WORKFLOW.encode())
        self.assertIn("contents: read",WORKFLOW);self.assertNotIn("pull_request:",WORKFLOW)
        self.assertIn("macos-15-intel",WORKFLOW)
        raw,meta=make_archive("ipa",m)
        self.assertTrue(archive_payload(raw,"ipa",meta,dict(commit=COMMIT,manifest=m)))
        with self.assertRaises(web.HTTPConflict):archive_payload(raw,"ipa",meta,dict(commit="1"*40,manifest=m))
        with self.assertRaises(web.HTTPConflict):archive_payload(raw,"ipa",dict(meta,digest="sha256:"+"1"*64),dict(commit=COMMIT,manifest=m))
        with self.assertRaises(web.HTTPConflict):project_files(dict(BUNDLE,sourceSha="0"*64),"fixture_app")

class FactoryHTTP(unittest.IsolatedAsyncioTestCase):
    async def test_real_auth_and_client_cannot_invent_success(self):
        import os,secrets
        from unittest.mock import patch
        from aiohttp.test_utils import TestClient,TestServer
        from backend.contract import Contract
        from backend.server import create_app
        with patch.dict(os.environ,{"COLAB_AGENT_ACCESS":"write","COLAB_REVIEW_PROJECT":"P","COLAB_REVIEW_ROOT":"","COLAB_REVIEW_BRANCH":"","COLAB_REVIEW_COMMIT":""}):
            token=secrets.token_urlsafe(36)
            app=create_app("factory",token,providers={},probe=AsyncMock(return_value={}),strict=True)
            async with TestClient(TestServer(app)) as api:
                info=await (await api.get("/v1/hello",params={"api":"2","nonce":secrets.token_hex(16)})).json()
                auth={"Authorization":Contract("factory",token,info["epoch"]).bearer.decode()}
                route="/v1/agent/factory-build";body=dict(op="repos",project="P",epoch=info["epoch"])
                self.assertEqual((await api.post(route,json=body)).status,401)
                valid=await api.post(route,json=body,headers=auth)
                self.assertEqual(valid.status,200);self.assertEqual((await valid.json())["rows"],[])
                self.assertEqual((await api.post(route,json=dict(body,project="other"),headers=auth)).status,403)
                self.assertEqual((await api.post(route,json=dict(body,op="verified",built=True),headers=auth)).status,400)

class GeneratedRefRecovery(unittest.IsolatedAsyncioTestCase):
    async def test_literal_scoped_ref_readback_after_uncertain_write(self):
        from types import SimpleNamespace
        from unittest.mock import AsyncMock, patch
        branch="factory/run-"+"a"*32
        t=SimpleNamespace(request=AsyncMock(return_value={"ref":"refs/heads/"+branch,"object":{"sha":COMMIT}}))
        controller=SimpleNamespace(save=lambda j,s,r=None:j.update(status=s,reason=r))
        job=dict(branch=branch,commit=COMMIT,status="ref_uncertain")
        await FactoryBuild.reconcile(controller,job,t,None)
        t.request.assert_awaited_once_with(None,"/git/ref/heads/"+branch)
        self.assertTrue(job["published"]);self.assertEqual(job["status"],"waiting")
        for bad in ("main","factory/run-../../main","factory/run-%2fmain"):
            with self.assertRaises(web.HTTPConflict):
                await FactoryBuild.reconcile(controller,dict(branch=bad,commit=COMMIT),t,None)

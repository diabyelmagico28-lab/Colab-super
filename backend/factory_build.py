"""Approved, exact-source GitHub factory delivery. No shell or build on the server."""
import asyncio
import base64
import hashlib
import io
import json
import os
import plistlib
import struct
import re
import secrets
import time
import zipfile
from urllib.parse import quote,urlsplit,urlencode

from aiohttp import ClientError,web
from .app_plans import _ID
from .github_installation import bounded,check
from .github_workspace import blob
from .factory_build_workflow import project_files,WORKFLOW_PATH,APK,IPA
from .log_redaction import redact

LIMIT=96<<20
CHUNK=256<<10
CACHE_AUTH_SECONDS=30
PRIMARY="diabyelmagico28-lab/colab-super"
JOBS={
    "verify": {"Checkout exact source","Verify source manifest","Setup pinned Flutter","Resolve approved SDK dependencies","Analyze generated application","Run original widget tests","Run independent acceptance tests","Confirm unchanged source"},
    "build_android":{"Checkout exact source","Setup Java","Setup pinned Flutter","Generate separate Android runner","Build test APK","Verify APK and package evidence","Upload APK artifact"},
    "build_ios":{"Checkout exact source","Setup pinned Flutter","Generate separate iOS runner","Build unsigned iOS app","Verify arm64 and package IPA","Upload IPA artifact"},
}
ARTIFACTS={"apk":("Factory-test-apk",APK),"ipa":("Factory-unsigned-ipa",IPA)}
SHA=re.compile(r"[0-9a-f]{40}")
HASH=re.compile(r"[0-9a-f]{64}")


def sha(data):return hashlib.sha256(data).hexdigest()

def gitsha(value):
    check(isinstance(value,str) and SHA.fullmatch(value))
    return value


class Transport:
    """Use only an already selected GitHub workspace and its scoped user token."""
    def __init__(self,session):
        self.session=session;self.ws=session.workspace
        self.repo=self.ws.repo;self.base=self.ws.base

    async def identity(self,client):
        s=self.session;w=self.ws
        check(s.workspace is w and s.access and not s.revoking and s.expiry>time.monotonic())
        check(w.repo.lower()!=PRIMARY and w.repo.lower()!=os.getenv("COLAB_GITHUB_REPO","").lower())
        check(re.fullmatch(r"[A-Za-z0-9_-]+/[A-Za-z0-9_-][A-Za-z0-9_.-]*",w.repo))
        await s.identity(client)
        await s.permitted(client,w.installation,w.page,w.repo,int(w.number))
        await w.identify(client)
        info=await s.get(client,w.base)
        check(str(info["id"])==w.number and str(info["owner"]["id"])==w.owner and info["full_name"]==w.repo)
        # Only public standard runners are guaranteed free. Never silently publish private material.
        check(info.get("private") is False and info.get("visibility")=="public" and info.get("archived") is False
              and info.get("permissions",{}).get("push") is True and "contents" in w.tokens)
        default=info["default_branch"]
        check(isinstance(default,str) and default and not default.startswith("factory/run-"))
        return dict(repo=w.repo,repoId=w.number,owner=w.owner,user=s.user,default=default,public=True)

    async def request(self,client,path,method="GET",body=None,archive=False):
        check(self.session.access and self.session.workspace is self.ws and self.session.expiry>time.monotonic()
              and path.startswith("/") and not path.startswith("//"))
        headers={"Authorization":"Bearer "+self.session.access,"Accept":"application/vnd.github+json",
                 "X-GitHub-Api-Version":"2026-03-10"}
        try:
            api_base = getattr(self.session, "api_base", "https://api.github.com")
            async with client.request(method,api_base+self.base+path,headers=headers,
                                      json=body,allow_redirects=False) as r:
                if archive:
                    link=r.headers.get("Location","");u=urlsplit(link)
                    check(r.status==302 and u.scheme=="https" and u.username is None and u.port in (None,443)
                          and not u.fragment and "\\" not in link and
                          (u.hostname or "").endswith((".blob.core.windows.net",".actions.githubusercontent.com")))
                elif r.status==(201 if method=="POST" else 200):
                    value=json.loads(await bounded(r,2_000_000))
                    check(isinstance(value,dict) and not value.get("errors"));return value
                else:
                    raise {401:web.HTTPForbidden,403:web.HTTPForbidden,404:web.HTTPNotFound,
                           409:web.HTTPConflict,422:web.HTTPUnprocessableEntity,429:web.HTTPTooManyRequests}.get(r.status,web.HTTPBadGateway)()
            async with client.get(link,allow_redirects=False) as r:
                check(r.status==200)
                return await bounded(r,LIMIT)
        except (ClientError,ValueError,TypeError,KeyError,RecursionError):
            raise web.HTTPBadGateway() from None


def archive_payload(raw,kind,meta,job):
    """Check GitHub archive digest, exact manifest and commit, payload digest and container."""
    name=ARTIFACTS[kind][1]
    try:
        check(len(raw)<=LIMIT and meta.get("digest")=="sha256:"+sha(raw))
        with zipfile.ZipFile(io.BytesIO(raw)) as z:
            rows=z.infolist()
            expected={name,name+".sha256","source-commit.txt","source-manifest.json"}
            check(len(rows)==4 and {x.filename for x in rows}==expected)
            for x in rows:
                check(not x.is_dir() and ((x.external_attr>>16)&0o170000) in (0,0o100000)
                      and 0<x.file_size<=(LIMIT if x.filename==name else 16000))
            check(z.read("source-commit.txt").decode().strip()==job["commit"])
            check(json.loads(z.read("source-manifest.json"))==job["manifest"])
            data=z.read(name)
            check(z.read(name+".sha256").decode().strip().split()==[sha(data),name])
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            rows=z.infolist();names={x.filename for x in rows}
            check(len(rows)==len(names) and len(rows)<30000 and sum(x.file_size for x in rows)<(512<<20))
            check(all(not x.filename.startswith("/") and "\\" not in x.filename and
                      ".." not in x.filename.split("/") for x in rows))
            required={"AndroidManifest.xml","classes.dex"} if kind=="apk" else {
                "Payload/Runner.app/Runner","Payload/Runner.app/Info.plist"}
            check(required<=names)
            if kind=="apk":
                with z.open("classes.dex") as f:check(re.fullmatch(rb"dex\n[0-9]{3}\x00",f.read(8)))
                with z.open("AndroidManifest.xml") as f:check(f.read(4)==b"\x03\x00\x08\x00")
            else:
                prefix="Payload/Runner.app/"
                with z.open(prefix+"Runner") as f:
                    head=f.read(8)
                    check(len(head)==8 and head[:4]==b"\xcf\xfa\xed\xfe" and struct.unpack("<I",head[4:])[0]==0x100000c)
                check(z.getinfo(prefix+"Info.plist").file_size<1_000_000)
                info=plistlib.loads(z.read(prefix+"Info.plist"))
                check(info["CFBundleExecutable"]=="Runner" and info["CFBundlePackageType"]=="APPL")
            check(z.testzip() is None)
        return data
    except (ValueError,TypeError,KeyError,UnicodeError,zipfile.BadZipFile,RuntimeError,NotImplementedError,plistlib.InvalidFileException,struct.error):
        raise web.HTTPConflict() from None


class FactoryBuild:
    def __init__(self,verifier,accounts,transport=Transport):
        self.verifier=verifier;self.builder=verifier.builder;self.agent=verifier.agent
        self.accounts=accounts;self.transport=transport;self.db=verifier.db
        self.lock=asyncio.Lock();self.tasks={};self.cache=None;self.cache_auth=None
        self.db.execute("CREATE TABLE IF NOT EXISTS factory_build(scope TEXT,id TEXT,data TEXT,PRIMARY KEY(scope,id))")

    def lookup(self,key):
        row=self.db.execute("SELECT data FROM factory_build WHERE scope=? AND id=?",(self.agent.scope,key)).fetchone()
        return json.loads(row[0]) if row else None

    def save(self,j,state,reason=None):
        j.update(status=state,reason=reason,revision=j["revision"]+1,updated=int(time.time()))
        with self.db:self.db.execute("INSERT OR REPLACE INTO factory_build VALUES(?,?,?)",(self.agent.scope,j["id"],json.dumps(j)))

    def public(self,j,d):
        return {**{k:v for k,v in j.items() if k not in ("epoch","approval","expiry","manifest","identity","workspace")},
                "project":d["project"],"epoch":d["epoch"],"verified":j["status"] in ("artifacts_pending","built"),
                "built":j["status"]=="built","published":j.get("published",False)}

    def session(self,key):
        self.accounts.prune()
        for s in self.accounts.sessions.values():
            w=s.workspace
            if w and w.key==key and s.access and not s.revoking:return s
        raise web.HTTPForbidden()

    async def selection(self,job,client):
        await self.builder._pin(dict(project=self.agent.review.project,epoch=job["epoch"]))
        t=self.transport(self.session(job["workspace"]))
        check(await t.identity(client)==job["identity"])
        return t

    async def source(self,j):
        v=self.verifier._lookup(j["verification"])
        check(v and v["status"]=="prepared" and v["revision"]==j["verificationRevision"] and v["epoch"]==j["epoch"])
        b,_=await self.verifier._source(v)
        files,manifest=project_files(v["bundle"],b["name"])
        # A model may not authorize its own publishing; screen contents again.
        check(all(redact(x.decode())==x.decode() for p,x in files.items() if p!=WORKFLOW_PATH))
        return files,manifest

    async def publish(self,key,client):
        j=self.lookup(key)
        try:
            async with asyncio.timeout(90):
                t=await self.selection(j,client);files,manifest=await self.source(j)
                check(manifest==j["manifest"])
                parent=gitsha((await t.request(client,"/git/ref/heads/"+quote(j["identity"]["default"],safe="")))["object"]["sha"])
                entries=[]
                for path,data in sorted(files.items()):
                    result=await t.request(client,"/git/blobs","POST",dict(content=base64.b64encode(data).decode(),encoding="base64"))
                    check(result["sha"]==blob(data));entries.append(dict(path=path,mode="100644",type="blob",sha=result["sha"]))
                tree=gitsha((await t.request(client,"/git/trees","POST",dict(tree=entries)))["sha"])
                indexed=await t.request(client,"/git/trees/"+tree+"?recursive=1")
                check(indexed["sha"]==tree and indexed["truncated"] is False)
                actual=[{k:x[k] for k in ("path","mode","type","sha")} for x in indexed["tree"] if x["type"]!="tree"]
                check(sorted(actual,key=lambda x:x["path"])==entries)
                expected_dirs={"/".join(x["path"].split("/")[:i]) for x in entries for i in range(1,len(x["path"].split("/")))}
                check({x["path"] for x in indexed["tree"] if x["type"]=="tree"}==expected_dirs)
                commit=gitsha((await t.request(client,"/git/commits","POST",dict(message="Factory: approved generated project",tree=tree,parents=[parent])))["sha"])
                # Persist the intent BEFORE the only operation that creates a visible ref.
                await self.selection(j,client);_,manifest=await self.source(j);check(manifest==j["manifest"])
                j.update(commit=commit,tree=tree);self.save(j,"ref_uncertain")
                ref=await t.request(client,"/git/refs","POST",dict(ref="refs/heads/"+j["branch"],sha=commit))
                check(ref["ref"]=="refs/heads/"+j["branch"] and ref["object"]["sha"]==commit)
                j["published"]=True;self.save(j,"waiting")
        except (Exception,asyncio.CancelledError):
            j=self.lookup(key)
            if j and j["status"]=="publishing": self.save(j,"failed","pre_ref_failed")
            # If commit/ref submission was uncertain, never create a second ref.
            if j and j["status"]=="ref_uncertain": self.save(j,"ref_uncertain","reconcile_required")
        finally:self.tasks.pop(key,None)

    async def reconcile(self,j,t,client):
        # This ref is generated by this controller, not arbitrary user input.
        # Preserve the literal branch separator; some GitHub API transports
        # reject an encoded slash even though the created branch exists.
        check(isinstance(j.get("branch"),str) and re.fullmatch(r"factory/run-[0-9a-f]{32}",j["branch"]))
        path="/git/ref/heads/"+j["branch"]
        try:ref=await t.request(client,path)
        except web.HTTPNotFound:
            self.save(j,"ref_uncertain","ref_not_observed");return
        check(ref["ref"]=="refs/heads/"+j["branch"] and ref["object"]["sha"]==j["commit"])
        j["published"]=True;self.save(j,"waiting")

    async def refresh(self,j,t,client):
        if j["status"]=="ref_uncertain":
            await self.reconcile(j,t,client)
        if j["status"] not in ("waiting","running","artifacts_pending"):return
        query=urlencode(dict(branch=j["branch"],head_sha=j["commit"],event="push",per_page=30))
        result=await t.request(client,"/actions/runs?"+query)
        matches=[r for r in result["workflow_runs"] if r.get("head_sha")==j["commit"] and
                 r.get("head_branch")==j["branch"] and r.get("path")==WORKFLOW_PATH and
                 str(r.get("repository",{}).get("id"))==j["identity"]["repoId"] and r.get("event")=="push"]
        if not matches:return
        check(len(matches)==1)
        r=matches[0];check(type(r["id"]) is int and r.get("run_attempt")==1)
        check(j.get("run",r["id"])==r["id"])
        j["run"]=r["id"]
        if r["status"]!="completed":self.save(j,"running");return
        if r["conclusion"]!="success":
            # A repair decision may use only a confirmed failed test/analyzer
            # step from this exact run, never hidden output or model claims.
            jobs=await t.request(client,f"/actions/runs/{j['run']}/jobs?per_page=50")
            rows=[x for x in jobs.get("jobs",[]) if x.get("name")=="verify" and
                  x.get("head_sha")==j["commit"] and x.get("conclusion")=="failure"]
            if len(rows)==1:
                categories={"Analyze generated application":"analyze",
                            "Run original widget tests":"visible",
                            "Run independent acceptance tests":"independent"}
                failed=[categories[x["name"]] for x in rows[0].get("steps",[])
                        if x.get("conclusion")=="failure" and x.get("name") in categories]
                if len(failed)==1:j["diagnostic"]={"failedStage":failed[0]}
            self.save(j,"failed","workflow_failed");return
        jobs=await t.request(client,f"/actions/runs/{j['run']}/jobs?per_page=50")
        check(jobs["total_count"]==len(JOBS)==len(jobs["jobs"]))
        for row in jobs["jobs"]:
            check(row["name"] in JOBS and row["conclusion"]=="success" and row["head_sha"]==j["commit"])
            done={s["name"] for s in row["steps"] if s.get("conclusion")=="success"}
            check(JOBS[row["name"]]<=done)
        check({row["name"] for row in jobs["jobs"]}==set(JOBS))
        result=await t.request(client,f"/actions/runs/{j['run']}/artifacts?per_page=50")
        check(result["total_count"]==2==len(result["artifacts"]))
        artifacts={}
        for kind,(name,_) in ARTIFACTS.items():
            rows=[x for x in result["artifacts"] if x["name"]==name]
            check(len(rows)==1);a=rows[0]
            check(a["expired"] is False and type(a["id"]) is int and 0<a["size_in_bytes"]<=LIMIT
                  and isinstance(a.get("digest"),str) and re.fullmatch(r"sha256:[0-9a-f]{64}",a["digest"]))
            artifacts[kind]={k:a[k] for k in ("id","digest","size_in_bytes")}
        check(j.get("artifacts",artifacts)==artifacts)
        j["artifacts"]=artifacts;self.save(j,"artifacts_pending")

    async def artifact(self,j,t,kind,client):
        check(kind in ARTIFACTS and j["status"] in ("artifacts_pending","built"))
        meta=j["artifacts"][kind];cachekey=(self.agent.scope,j["id"],kind,meta["digest"])
        if self.cache and self.cache[0]==cachekey:return self.cache[1]
        self.cache=None;self.cache_auth=None
        raw=await t.request(client,f"/actions/artifacts/{meta['id']}/zip",archive=True)
        data=await asyncio.to_thread(archive_payload,raw,kind,meta,j)
        j.setdefault("payloads",{})[kind]={"size":len(data),"sha256":sha(data),"name":ARTIFACTS[kind][1]}
        self.save(j,"built" if set(j["payloads"])==set(ARTIFACTS) else "artifacts_pending")
        self.cache=(cachekey,data)
        return data

    async def close(self):
        tasks=list(self.tasks.values())
        for task in tasks:task.cancel()
        await asyncio.gather(*tasks,return_exceptions=True);self.cache=None;self.cache_auth=None

    async def handle(self,d,client):
        fields={"repos":set(),"preview":{"id","verification","verificationRevision","workspace"},
                "start":{"id","revision","approval","publish","build"},"status":{"id"},
                "artifact":{"id","kind","offset"}}
        op=d.get("op") if isinstance(d,dict) else None
        if not isinstance(op,str) or op not in fields or set(d)!=fields[op]|{"op","project","epoch"}:raise web.HTTPBadRequest()
        async with asyncio.timeout(30),self.lock:
            await self.builder._pin(d)
            if op=="repos":
                self.accounts.prune()
                pat_error=None
                ensure_pat=getattr(self.accounts,"ensure_pat_workspace",None)
                if ensure_pat is not None and client is not None:
                    _,pat_error=await ensure_pat(client)
                rows=[]
                for s in self.accounts.sessions.values():
                    if s.workspace and s.access and not s.revoking and "contents" in s.workspace.tokens:
                        w=s.workspace
                        if w.repo.lower()!=PRIMARY and w.repo.lower()!=os.getenv("COLAB_GITHUB_REPO","").lower():
                            rows.append(dict(workspace=w.key,repo=w.repo,mode="pat" if getattr(s,"is_pat",False) else "app"))
                return dict(
                    project=d["project"],
                    epoch=d["epoch"],
                    rows=rows,
                    patConfigured=bool(os.getenv("COLAB_GITHUB_PAT","").strip()),
                    githubAppConfigured=bool(os.getenv("COLAB_GITHUB_CLIENT_ID","").strip() and os.getenv("COLAB_GITHUB_CLIENT_SECRET","").strip()),
                    buildRepo=os.getenv("COLAB_GITHUB_BUILD_REPO","").strip(),
                    patError=pat_error,
                )
            key=d["id"]
            if not isinstance(key,str) or not _ID.fullmatch(key):raise web.HTTPBadRequest()
            j=self.lookup(key)
            if op=="preview":
                check(isinstance(d["verification"],str) and _ID.fullmatch(d["verification"]) and
                      type(d["verificationRevision"]) is int and isinstance(d["workspace"],str))
                b={k:d[k] for k in ("verification","verificationRevision","workspace","epoch")}
                if j:
                    check(all(j[k]==v for k,v in b.items()))
                    if j["status"]=="preview" and j["expiry"]<=time.time():
                        await self.selection(j,client);await self.source(j)
                        j.update(approval=secrets.token_hex(32),expiry=time.time()+600);self.save(j,"preview")
                    return {**self.public(j,d),**({"approval":j["approval"]} if j["status"]=="preview" else {})}
                if self.db.execute("SELECT COUNT(*) FROM factory_build WHERE scope=?",(self.agent.scope,)).fetchone()[0]>=24:
                    raise web.HTTPTooManyRequests()
                t=self.transport(self.session(d["workspace"]));identity=await t.identity(client)
                j=dict(id=key,revision=0,**b,identity=identity,repo=identity["repo"],branch="factory/run-"+secrets.token_hex(16))
                _,manifest=await self.source(j);j.update(manifest=manifest,sourceSha=manifest["sourceSha"],
                    verificationSha=manifest["verificationSha"],approval=secrets.token_hex(32),expiry=time.time()+600)
                self.save(j,"preview");return {**self.public(j,d),"approval":j["approval"]}
            if not j:raise web.HTTPNotFound()
            check(j["epoch"]==d["epoch"])
            if op=="start":
                check(j["status"]=="preview" and type(d["revision"]) is int and j["revision"]==d["revision"] and
                      j["expiry"]>time.time() and d["publish"] is True and d["build"] is True and
                      isinstance(d["approval"],str) and secrets.compare_digest(j["approval"],d["approval"]))
                await self.selection(j,client);await self.source(j)
                check(not self.tasks)
                j.pop("approval");self.save(j,"publishing")
                self.tasks[key]=asyncio.create_task(self.publish(key,client))
            elif op=="status":
                if j["status"]=="publishing" and key not in self.tasks:
                    self.save(j,"failed","worker_lost_before_ref")
                if key not in self.tasks and j["status"] in ("ref_uncertain","waiting","running","artifacts_pending"):
                    await self.refresh(j,await self.selection(j,client),client)
            else:
                check(isinstance(d["kind"],str) and d["kind"] in ARTIFACTS and type(d["offset"]) is int and d["offset"]>=0 and d["offset"]%CHUNK==0)
                # Each chunk still checks signed project/epoch, selected
                # account liveness, workspace identity and exact public artifact
                # cache key. A short identity receipt avoids a GitHub API round
                # trip per 256 KiB for already-downloaded verified public bytes.
                session=self.session(j["workspace"])
                kind=d["kind"]
                meta=j.get("artifacts",{}).get(kind,{})
                key=(self.agent.scope,j["id"],kind,meta.get("digest"))
                auth=self.cache_auth
                if (j["status"] in ("artifacts_pending","built") and j["identity"].get("public") is True and
                        self.cache and self.cache[0]==key and auth and auth[0] is session and
                        auth[1] is session.workspace and auth[2]==id(session.access) and
                        auth[3]==j["epoch"] and auth[4]>time.monotonic()):
                    data=self.cache[1]
                else:
                    data=await self.artifact(j,await self.selection(j,client),kind,client)
                    # Identity was revalidated by selection. Invalidate if the
                    # session is replaced or revoked before the next chunk.
                    if self.session(j["workspace"]) is session:
                        self.cache_auth=(session,session.workspace,id(session.access),j["epoch"],time.monotonic()+CACHE_AUTH_SECONDS)
                check(d["offset"]<len(data))
                part=data[d["offset"]:d["offset"]+CHUNK]
                return {**self.public(j,d),"kind":d["kind"],"offset":d["offset"],"chunk":base64.b64encode(part).decode()}
            return self.public(j,d)

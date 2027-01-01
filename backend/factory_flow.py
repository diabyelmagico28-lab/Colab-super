"""Durable idea-to-verified-build orchestration over the existing scoped services.

No local installation/build; no user-declared PASS; explicit plan approval and
public-source approval. Source-only bounded repairs preserve both test digests.
"""
import asyncio
import base64
import difflib
import hashlib
import io
import json
import re
import secrets
import time
import zipfile

from aiohttp import web
from .app_plans import _ID
from .github_installation import check
from .project_builder import _NAME, _source, seal, exact_owner_source
from .project_verifier import unpack, verify_archive, propose_repair, digest, _TEST_FILE
from .flutter_sdk_knowledge import safe_sdk_migration

TERMINAL={"complete","blocked","paused"}

def key_for(*args):
    return hashlib.sha256(json.dumps(args,separators=(",",":")).encode()).hexdigest()[:32]


class FactoryFlow:
    def __init__(self,verifier,build,*,repair=propose_repair,compiler_fix=None,poll=3,delivery_poll=12):
        self.verifier=verifier; self.builder=verifier.builder;self.build=build
        self.agent=verifier.agent;self.db=verifier.db
        self.repair=repair;self.compiler_fix=compiler_fix;self.poll=poll;self.delivery_poll=delivery_poll
        self.lock=asyncio.Lock();self.running={}
        self.db.execute("CREATE TABLE IF NOT EXISTS factory_flow(scope TEXT,id TEXT,data TEXT,PRIMARY KEY(scope,id))")

    def lookup(self,key):
        row=self.db.execute("SELECT data FROM factory_flow WHERE scope=? AND id=?",(self.agent.scope,key)).fetchone()
        return json.loads(row[0]) if row else None

    def save(self,j,status,reason=None):
        j.update(status=status,reason=reason,revision=j["revision"]+1,updated=int(time.time()))
        with self.db:self.db.execute("INSERT OR REPLACE INTO factory_flow VALUES(?,?,?)",(self.agent.scope,j["id"],json.dumps(j)))

    def pin(self,j):
        return dict(project=self.agent.review.project,epoch=j["epoch"])

    async def call(self,service,op,j,**body):
        return await service.handle(dict(op=op,**self.pin(j),**body),self.client)

    async def ensure(self,j):
        await self.builder._pin(self.pin(j))
        return self.builder._approved(j["plan"],j["planRevision"],j["epoch"])

    def public(self,j):
        output={k:v for k,v in j.items() if k not in ("epoch","workspace","approvedIdentity","seen","originalBuilder")}
        output.update(project=self.agent.review.project,epoch=j["epoch"],verified=False,built=False,published=False)
        b=self.build.lookup(j.get("buildId",""))
        if b:
            receipt=self.build.public(b,self.pin(j))
            output["delivery"]=receipt
            output["published"]=receipt["published"]
            if j["status"]=="complete":
                check(receipt["verified"] and receipt["built"])
                output.update(verified=True,built=True)
            if j["status"]=="awaiting_publish" and b.get("status")=="preview" and b.get("expiry",0)>time.time():
                output["approval"]=b["approval"]
        return output

    def spawn(self,j,client):
        if j["id"] in self.running:return
        self.client=client
        self.running[j["id"]]=asyncio.create_task(self.run(j["id"],client))

    async def step(self,j,client):
        self.client=client
        plan=await self.ensure(j)
        state=j["status"]
        if state=="generating":
            b=await self.call(self.builder,"start",j,id=j["builderId"],plan=j["plan"],planRevision=j["planRevision"],name=j["name"])
            if b["status"]=="source_ready":
                j["builderRevision"]=b["revision"];j["sourceSha"]=b["sha256"]
                j["seen"]=[b["sha256"]];self.save(j,"independent")
            elif b["status"] in ("failed","interrupted","cancelled"):
                if b["status"]!="cancelled" and b.get("attempts",1)<3:
                    await self.call(self.builder,"retry",j,id=b["id"],revision=b["revision"])
                else:self.save(j,"blocked","source_generation_failed")
            return
        if state=="independent":
            v=await self.call(self.verifier,"prepare",j,id=j["verificationId"],builder=j["builderId"],builderRevision=j["builderRevision"])
            if v["status"]=="prepared":
                j.update(verificationRevision=v["revision"],independentSha=v["independentSha"],
                         verificationSha=v["sha256"])
                self.save(j,"preview")
            elif v["status"] in ("failed","interrupted","cancelled"):
                self.save(j,"blocked","independent_test_generation_failed")
            return
        if state=="preview":
            r=await self.call(self.build,"preview",j,id=j["buildId"],verification=j["verificationId"],
                              verificationRevision=j["verificationRevision"],workspace=j["workspace"])
            check(r["verificationSha"]==j["verificationSha"] and r["sourceSha"]==j["sourceSha"])
            b=self.build.lookup(j["buildId"])
            if j["attempt"]==0:
                self.save(j,"awaiting_publish")
            else:
                # Original explicit consent authorizes at most N same-spec
                # repairs in the same repo under immutable tests.
                check(j["attempt"]<=j["maxRepairs"] and b["identity"]==j["approvedIdentity"])
                self.save(j,"submit")
            return
        if state=="submit":
            b=self.build.lookup(j["buildId"]);check(b and b["identity"]==j["approvedIdentity"])
            if b["status"]=="preview":
                r=await self.call(self.build,"start",j,id=b["id"],revision=b["revision"],approval=b["approval"],publish=True,build=True)
                check(r["verificationSha"]==j["verificationSha"])
            self.save(j,"delivery")
            return
        if state=="delivery":
            b=await self.call(self.build,"status",j,id=j["buildId"])
            if b["status"]=="failed":
                diagnostic=b.get("diagnostic")
                if isinstance(diagnostic,dict) and set(diagnostic)=={"failedStage"} and diagnostic["failedStage"] in ("analyze","visible","independent") and j["attempt"]<j["maxRepairs"]:
                    j["diagnostic"]=diagnostic;self.save(j,"repairing")
                else:self.save(j,"blocked","external_build_or_verification_failed")
            elif b["status"] in ("artifacts_pending","built"):
                self.save(j,"validating")
            return
        if state=="repairing":
            await self.repair_candidate(j,plan,client)
            return
        if state=="validating":
            # The underlying artifact handler downloads and validates the ENTIRE
            # archive before returning a chunk. We keep only verified metadata.
            for kind in ("apk","ipa"):
                await self.ensure(j)
                b=self.build.lookup(j["buildId"])
                if kind not in b.get("payloads",{}):
                    await self.call(self.build,"artifact",j,id=j["buildId"],kind=kind,offset=0)
            b=self.build.lookup(j["buildId"])
            check(b["status"]=="built" and set(b["payloads"])=={"apk","ipa"})
            self.save(j,"complete")
            return
        raise web.HTTPConflict()

    async def repair_candidate(self,j,plan,client):
        v=self.verifier._lookup(j["verificationId"])
        check(v and v["status"]=="prepared" and v["sha256"]==j["verificationSha"] and v["independentSha"]==j["independentSha"])
        source,_=await self.verifier._source(v)
        original=self.builder._lookup(j["originalBuilder"])
        check(original and original["status"]=="source_ready")
        before=unpack(source["artifact"]);first=unpack(original["artifact"])
        # Optional trusted compiler worker is configured by the administrator,
        # never by model or HTTP client. It sees the immutable verification bundle,
        # but the model receives only implementation and typed failure category.
        proposed=None;method="model";compiler_result="not_requested"
        if self.compiler_fix is not None and j["diagnostic"].get("failedStage")=="analyze":
            try:
                async with asyncio.timeout(180):
                    fixed=await self.compiler_fix(v["bundle"])
                if safe_sdk_migration(before["lib/main.dart"],fixed):
                    proposed=fixed;method="compiler";compiler_result="candidate"
                else:compiler_result="unavailable" if fixed is None else "rejected"
            except (OSError,RuntimeError,TimeoutError,ValueError):
                # Safe absence of a compiler worker is not evidence of repair.
                compiler_result="unavailable"
        if proposed is None:
            proposed=await self.repair(self.agent.jobs,client,j["name"],before["lib/main.dart"],j["diagnostic"],spec=plan["proposal"])
        code=_source(json.dumps({"source":proposed}),"app",j["name"])
        exact_owner_source(code,plan["proposal"],"app")
        check(code!=before["lib/main.dart"] and
              sum(1 for x in difflib.ndiff(first["lib/main.dart"].splitlines(),code.splitlines()) if x.startswith(("+ ","- ")))<=150)
        artifact=seal({**before,"lib/main.dart":code})
        check(artifact["sha256"] not in j["seen"] and
              all(artifact["files"][p]==original["artifact"]["files"][p] for p in before if p!="lib/main.dart"))
        with zipfile.ZipFile(io.BytesIO(base64.b64decode(v["bundle"]["bytes"],validate=True))) as z:
            independent=z.read(_TEST_FILE).decode()
        check(digest(independent.encode())==j["independentSha"])
        bundle=verify_archive(artifact,independent,j["name"])
        check(bundle["independentSha"]==j["independentSha"])
        await self.ensure(j)
        attempt=j["attempt"]+1
        bid=key_for(j["id"],"builder",attempt);vid=key_for(j["id"],"verify",attempt)
        # Persist both trusted internal snapshots together with the flow transition.
        # They are new immutable local records, not edits to the original source.
        check(not self.builder._lookup(bid) and not self.verifier._lookup(vid))
        b={**{k:source[k] for k in ("plan","planRevision","name","epoch","model")},
           "id":bid,"revision":0,"step":"source_ready","attempts":1,"artifact":artifact,
           "sha256":artifact["sha256"],"size":artifact["size"],"files":artifact["files"]}
        nv=dict(id=vid,epoch=j["epoch"],builder=bid,builderRevision=1,revision=0,
                bundle=bundle,sourceSha=bundle["sourceSha"],independentSha=bundle["independentSha"],
                sha256=bundle["sha256"],size=bundle["size"],model=v["model"])
        # Explicit transaction rather than independently committed _save methods.
        now=int(time.time())
        b.update(status="source_ready",reason=None,revision=1,updated=now)
        nv.update(status="prepared",reason=None,revision=1,updated=now)
        j.setdefault("history",[]).append(dict(attempt=j["attempt"],sourceSha=j["sourceSha"],
            verificationSha=j["verificationSha"],buildId=j["buildId"],diagnostic=j["diagnostic"],repairMethod=method,compilerFix=compiler_result))
        j.update(attempt=attempt,builderId=bid,builderRevision=1,verificationId=vid,verificationRevision=1,
                 sourceSha=artifact["sha256"],verificationSha=bundle["sha256"],buildId=key_for(j["id"],"build",attempt),
                 seen=[*j["seen"],artifact["sha256"]],status="preview",reason=None,updated=now,revision=j["revision"]+1)
        with self.db:
            self.db.execute("INSERT INTO project_builder VALUES(?,?,?)",(self.agent.scope,bid,json.dumps(b)))
            self.db.execute("INSERT INTO project_verifier VALUES(?,?,?)",(self.agent.scope,vid,json.dumps(nv)))
            self.db.execute("INSERT OR REPLACE INTO factory_flow VALUES(?,?,?)",(self.agent.scope,j["id"],json.dumps(j)))

    async def run(self,key,client):
        try:
            async with asyncio.timeout(3600):
                while True:
                    j=self.lookup(key)
                    if j["status"] in TERMINAL|{"awaiting_publish"}:return
                    try:
                        await self.step(j,client)
                    except (web.HTTPForbidden,web.HTTPGone,web.HTTPConflict):
                        if j["status"]=="repairing":
                            j=self.lookup(key);self.save(j,"blocked","unsafe_or_unchanged_repair");return
                        # Stop automatic new writes. Reconnection must be explicit.
                        j=self.lookup(key);j["pausedFrom"]=j["status"];self.save(j,"paused","scope_or_authorization_changed")
                        return
                    except (TimeoutError,web.HTTPBadGateway,web.HTTPServiceUnavailable,web.HTTPTooManyRequests):
                        j=self.lookup(key);j["pausedFrom"]=j["status"];self.save(j,"paused","temporarily_unavailable")
                        return
                    await asyncio.sleep(self.delivery_poll if j["status"]=="delivery" else self.poll)
        except asyncio.CancelledError:
            raise
        except Exception:
            j=self.lookup(key)
            if j and j["status"] not in TERMINAL:self.save(j,"blocked","orchestration_failed")
        finally:self.running.pop(key,None)

    async def close(self):
        tasks=list(self.running.values())
        for t in tasks:t.cancel()
        await asyncio.gather(*tasks,return_exceptions=True)

    async def handle(self,d,client):
        fields={"start":{"id","plan","planRevision","name","workspace"},"status":{"id"},
                "approve":{"id","revision","approval","public","build","maxRepairs"},
                "pause":{"id"},"resume":{"id"},"artifact":{"id","kind","offset"}}
        op=d.get("op") if isinstance(d,dict) else None
        if not isinstance(op,str) or op not in fields or set(d)!=fields[op]|{"op","project","epoch"} or not isinstance(d["id"],str) or not _ID.fullmatch(d["id"]):
            raise web.HTTPBadRequest()
        async with self.lock:
            await self.builder._pin(d)
            key=d["id"];j=self.lookup(key)
            if op=="start":
                check(isinstance(d["plan"],str) and _ID.fullmatch(d["plan"]) and type(d["planRevision"]) is int and
                      isinstance(d["name"],str) and _NAME.fullmatch(d["name"]) and d["name"] not in {"flutter","flutter_test"} and
                      isinstance(d["workspace"],str))
                self.builder._approved(d["plan"],d["planRevision"],d["epoch"])
                self.build.session(d["workspace"])
                binding={k:d[k] for k in ("plan","planRevision","name","workspace","epoch")}
                if j:
                    check(all(j[k]==v for k,v in binding.items()))
                    return self.public(j)
                if self.running or self.db.execute("SELECT COUNT(*) FROM factory_flow WHERE scope=?",(self.agent.scope,)).fetchone()[0]>=12:
                    raise web.HTTPTooManyRequests()
                bid=key_for(key,"builder",0)
                j=dict(id=key,revision=0,**binding,attempt=0,maxRepairs=0,builderId=bid,originalBuilder=bid,
                       verificationId=key_for(key,"verify",0),buildId=key_for(key,"build",0),history=[])
                self.save(j,"generating");self.spawn(j,client)
                return self.public(j)
            if not j:raise web.HTTPNotFound()
            check(j["epoch"]==d["epoch"])
            await self.ensure(j)
            if op=="approve":
                b=self.build.lookup(j["buildId"])
                check(j["status"]=="awaiting_publish" and type(d["revision"]) is int and d["revision"]==j["revision"] and
                      d["public"] is True and d["build"] is True and type(d["maxRepairs"]) is int and 0<=d["maxRepairs"]<=3 and
                      b and b["status"]=="preview" and b["expiry"]>time.time() and isinstance(d["approval"],str) and secrets.compare_digest(d["approval"],b["approval"]))
                j.update(approvedIdentity=b["identity"],maxRepairs=d["maxRepairs"])
                self.save(j,"submit");self.spawn(j,client)
            elif op=="pause":
                check(j["status"] not in TERMINAL|{"awaiting_publish"})
                j["pausedFrom"]=j["status"];self.save(j,"paused","user_paused")
                task=self.running.get(key)
                if task:task.cancel();await asyncio.gather(task,return_exceptions=True)
            elif op=="resume":
                check(j["status"]=="paused" and j.get("pausedFrom") not in TERMINAL)
                self.save(j,j.pop("pausedFrom"));self.spawn(j,client)
            elif op=="status":
                if j["status"]=="awaiting_publish":
                    b=self.build.lookup(j["buildId"])
                    if b and b["expiry"]<=time.time():
                        await self.build.handle(dict(op="preview",**self.pin(j),id=b["id"],verification=j["verificationId"],
                            verificationRevision=j["verificationRevision"],workspace=j["workspace"]),client)
                elif j["status"] not in TERMINAL and key not in self.running:
                    self.spawn(j,client)
            elif op=="artifact":
                check(j["status"]=="complete")
                result=await self.build.handle(dict(op="artifact",**self.pin(j),id=j["buildId"],kind=d["kind"],offset=d["offset"]),client)
                return {**self.public(j),"kind":result["kind"],"offset":result["offset"],"chunk":result["chunk"]}
            return self.public(j)

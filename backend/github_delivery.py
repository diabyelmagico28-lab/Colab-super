"""Review one atomic change set. Persist intent before any external mutation."""

import asyncio
import base64
import hashlib
import json
import re
import secrets
import time
from pathlib import Path
from urllib.parse import quote

from aiohttp import web
from .agent_review import _git
from .agent_tasks import digest, valid_path
from .github_installation import check
from .github_result import track, download, WORKFLOW

# Only byte-identical reviewed workflows may coexist. Both added workflows
# are manual-only; the existing iOS build is still the sole automatic workflow.
TRUSTED = "4a1c13b7965424c2aa2c1ac60e84bc680e71251ae3d4e1f9b7e717225f5f1e5f"
TRUSTED_WORKFLOWS = {
    WORKFLOW: {TRUSTED, "1b36a72cebc57cffd0c208e6960a2753cedc90d8e566ab185e468b918e5870a8"},
    ".github/workflows/build-apk.yml": {"170a6f0a7a8ba7fc253920efc3c86d96671229cc4004694eb4d0eb75938d7a9f"},
    ".github/workflows/security-review.yml": {"66a863c7b8dfe9cc0069be948859e3c41807e7d3da6dc8400798666384f0fe3c"},
}


def check_workflow_paths(paths):
    check(WORKFLOW in paths and len(paths) == len(set(paths)) and set(paths) <= set(TRUSTED_WORKFLOWS))


def check_workflow_content(path, content):
    check(hashlib.sha256(content).hexdigest() in TRUSTED_WORKFLOWS[path])

MUTATION = """mutation Update($input:CreateCommitOnBranchInput!) {
  createCommitOnBranch(input:$input){commit{oid}}
}"""
FIELDS = {
    "Link": set(),
    "Unlink": set(),
    "Preview": {"id", "receipt", "action"},
    "Send": {"request", "push", "build"},
    "Status": {"request"},
    "Download": {"request", "offset"},
}


class Delivery:
    def __init__(self, a, gh):
        self.a, self.gh = a, gh
        self.pending = {}
        self.cache = None
        self.linked = False
        a.db.execute("""CREATE TABLE IF NOT EXISTS deliveries(
          scope TEXT, id TEXT, effect TEXT, data TEXT, PRIMARY KEY(scope,id), UNIQUE(scope,effect))""")

    async def call(self, d, client):
        op = d["op"][6:]
        if op not in FIELDS or set(d) != FIELDS[op] | {"op", "project", "epoch"}:
            raise web.HTTPForbidden()
        if op == "Unlink":
            if self.a.mode != "write" or not self.gh.tokens or not self.linked:
                raise web.HTTPForbidden()
            self.linked = False
            self.pending.clear()
            self.cache = None
            return await self.gh.revoke(client)
        try:
            try:
                identity = await self.gh.identify(client)
            except (web.HTTPException, KeyError, TypeError, ValueError, IndexError):
                self.pending.clear()
                self.linked = False
                self.cache = None
                raise
            self.scope = digest([self.a.scope, identity["account"], identity["repoId"], identity["repo"]])
            self.meta = dict(
                **identity,
                branch=self.a.review.branch,
                base=self.a.review.commit,
                project=d["project"],
                epoch=d["epoch"]
            )
            if op == "Link":
                self.linked = True
                tasks = (await self.a.dispatch(dict(d, op="list"), client))["tasks"]
                applied = [
                    dict(id=t["id"], path=t["path"], receipt=self.a.lookup(t["id"])["receipt"])
                    for t in tasks
                    if t["status"] == "applied"
                ]
                rows = self.a.db.execute(
                    "SELECT id FROM deliveries WHERE scope=? ORDER BY rowid DESC LIMIT 20", (self.scope,)
                )
                return dict(**self.meta, tasks=applied, requests=[row[0] for row in rows])
            check(self.linked)
            if self.a.mode != "write":
                raise web.HTTPForbidden()
            if op == "Preview":
                return await self.preview(client, d)
            key = d["request"]
            check(isinstance(key, str) and re.fullmatch("[a-f0-9]{32}", key))
            row = self.a.db.execute(
                "SELECT data FROM deliveries WHERE scope=? AND id=?", (self.scope, key)
            ).fetchone()
            if op == "Send":
                if row:
                    return self.public(json.loads(row[0]))
                return await self.send(client, d)
            check(row)
            item = json.loads(row[0])
            await self.reconcile(client, item)
            if item.get("run"):
                await track(self.gh, client, item)
            self.update(item)
            if op == "Download":
                check(item["state"] == "success")
                return await download(self, client, item, d["offset"])
            return self.public(item)
        except (KeyError, IndexError, TypeError, ValueError, AttributeError, RecursionError):
            raise web.HTTPBadGateway() from None

    def update(self, item):
        with self.a.db:
            self.a.db.execute(
                "UPDATE deliveries SET data=? WHERE scope=? AND id=?",
                (json.dumps(item), self.scope, item["request"]),
            )

    def public(self, item):
        return {k: v for k, v in item.items() if k not in ("blob", "effect", "receipt", "proof")}

    async def head(self, client):
        branch = self.meta["branch"]
        check(not re.fullmatch("[a-fA-F0-9]{40}", branch))
        info = await self.gh.request(client, self.gh.base + "/branches/" + quote(branch, safe=""))
        check(info["name"] == branch)
        return info["commit"]["sha"]

    async def change(self, d):
        if d["action"] == "dispatch":
            check(not d["id"] and not d["receipt"] and "actions" in self.gh.tokens)
            return dict(path="", diff="", checks=[], blob="", content="")
        if isinstance(d["id"], list):
            ids, receipts = d["id"], d["receipt"]
            check(
                isinstance(receipts, list)
                and 1 <= len(ids) == len(receipts) <= 12
                and all(isinstance(k, str) for k in ids)
                and len(ids) == len(set(ids))
            )
            parts = [await self.change(dict(d, id=k, receipt=r)) for k, r in zip(ids, receipts)]
            return group(parts)
        check(d["action"] == "push" and "contents" in self.gh.tokens and isinstance(d["id"], str))
        t = self.a.lookup(d["id"])
        check(
            t
            and t["status"] == "applied"
            and t["receipt"] == d["receipt"]
            and t["revision"] == 0
            and valid_path(t["path"])
            and t["path"] != "README.md"
            and t["after"] != t["before"]
            and t["after"]
            and await self.a.source(t["path"]) == (t["after"], 1)
        )
        raw = t["after"].encode()
        return dict(
            path=t["path"],
            diff=t["diff"],
            checks=t.get("checks", []),
            blob=hashlib.sha1(b"blob %d\0" % len(raw) + raw).hexdigest(),
            content=base64.b64encode(raw).decode(),
        )

    async def check_head(self, client):
        if await self.head(client) != self.meta["base"]:
            self.pending.clear()
            raise web.HTTPConflict()

    async def workflow(self, d):
        root = Path(self.a.review.root)
        files = await _git(
            root, "ls-tree", "-r", "--name-only", "-z", self.meta["base"], "--", ".github/workflows"
        )
        paths = [path.decode() for path in files.split(b"\0") if path]
        check_workflow_paths(paths)
        if d["action"] == "dispatch":
            self.check_dispatch()
        for path in paths:
            content = await _git(root, "cat-file", "blob", self.meta["base"] + ":" + path)
            check_workflow_content(path, content)
        return True

    async def preview(self, client, d):
        auto_workflow = await self.workflow(d)
        change = await self.change(d)
        await self.check_head(client)
        push = d["action"] == "push"
        auto = auto_workflow and push and self.meta["branch"] in ("main", "master")
        now = time.time()
        self.pending = {k: v for k, v in self.pending.items() if v["expires"] > now}
        if len(self.pending) >= 32:
            raise web.HTTPTooManyRequests()
        key = secrets.token_hex(16)
        item = dict(
            **self.meta,
            action=d["action"],
            request=key,
            id=d["id"],
            receipt=d["receipt"],
            auto=auto,
            expires=int(now) + 300,
            path=change["path"],
            blob=change["blob"],
            proof=digest(change),
            state="uncertain",
            sha="" if push else self.meta["base"],
            effect=digest([d["action"], self.meta["base"], change["path"], change["blob"]])
        )
        grants = dict(
            push=secrets.token_hex(32) if push else "",
            build=secrets.token_hex(32) if auto or not push else "",
        )
        self.pending[key] = dict(item=item, grants=grants, expires=item["expires"])
        return dict(**self.public(item), **grants, diff=change["diff"], checks=change["checks"])

    def check_dispatch(self):
        # The new pin creates a new AgentTasks scope. Check earlier pins too.
        for (raw,) in self.a.db.execute("SELECT data FROM deliveries"):
            old = json.loads(raw)
            if (
                old["repoId"] == self.meta["repoId"]
                and old["account"] == self.meta["account"]
                and old["state"] != "rejected"
                and old["auto"]
            ):
                check(old["sha"] and old["sha"] != self.meta["base"])

    async def send(self, client, d):
        p = self.pending.get(d["request"])
        if not p or any(p["grants"][k] != d[k] for k in ("push", "build")):
            raise web.HTTPForbidden()
        del self.pending[d["request"]]
        item = p["item"]
        check(all(item[k] == v for k, v in self.meta.items()))
        change = await self.change(item)
        check(digest(change) == item["proof"])
        await self.check_head(client)
        await self.a.pin(d)
        check(time.time() < p["expires"])
        with self.a.db:
            if item["action"] == "dispatch":
                self.check_dispatch()
            inserted = self.a.db.execute(
                "INSERT OR IGNORE INTO deliveries VALUES(?,?,?,?)",
                (self.scope, item["request"], item["effect"], json.dumps(item)),
            )
            check(inserted.rowcount == 1)
        try:
            async with asyncio.timeout(12):
                if item["action"] == "push":
                    payload = dict(
                        branch=dict(repositoryNameWithOwner=item["repo"], branchName=item["branch"]),
                        expectedHeadOid=item["base"],
                        message=dict(headline="Super " + item["request"]),
                        fileChanges=change.get("files")
                        or dict(additions=[dict(path=item["path"], contents=change["content"])]),
                    )
                    result = await self.gh.request(
                        client,
                        "/graphql",
                        "contents",
                        "POST",
                        dict(query=MUTATION, variables=dict(input=payload)),
                    )
                    sha = result["data"]["createCommitOnBranch"]["commit"]["oid"]
                    check(re.fullmatch("[a-f0-9]{40}", sha) and sha != item["base"])
                    item.update(sha=sha, state="waiting" if item["auto"] else "committed")
                else:
                    result = await self.gh.request(
                        client,
                        self.gh.base + "/actions/workflows/build-ipa.yml/dispatches",
                        "actions",
                        "POST",
                        dict(ref=item["branch"]),
                    )
                    run = result["workflow_run_id"]
                    check(type(run) is int and run > 0)
                    item.update(run=run, state="waiting")
        except (
            web.HTTPForbidden,
            web.HTTPNotFound,
            web.HTTPUnprocessableEntity,
            web.HTTPTooManyRequests,
        ) as exc:
            item.update(state="rejected", reason=exc.status)
        except (TimeoutError, web.HTTPException, KeyError, TypeError, ValueError):
            return self.public(item)
        self.update(item)
        return self.public(item)

    async def reconcile(self, client, item):
        if item["state"] == "rejected" or item["action"] != "push" or item.get("run"):
            return
        if not item["sha"]:
            sha = await self.head(client)
            if sha == item["base"]:
                return
            check(re.fullmatch("[a-f0-9]{40}", sha))
            commit = await self.gh.request(client, self.gh.base + "/commits/" + sha)
            check(
                commit["sha"] == sha
                and [p["sha"] for p in commit["parents"]] == [item["base"]]
                and commit["commit"]["message"] == "Super " + item["request"]
                and matches(commit["files"], item)
            )
            item.update(sha=sha, state="waiting" if item["auto"] else "committed")
            self.update(item)
        if item["auto"]:
            runs = await self.gh.request(
                client,
                self.gh.base + "/actions/workflows/build-ipa.yml/runs?event=push&head_sha=" + item["sha"],
            )
            if runs["total_count"] == 0:
                return
            check(runs["total_count"] == len(runs["workflow_runs"]) == 1)
            run = runs["workflow_runs"][0]["id"]
            check(type(run) is int and run > 0)
            item["run"] = run


def group(parts):
    parts = sorted(parts, key=lambda p: p["path"])
    paths = [p["path"] for p in parts]
    check(len(paths) == len(set(x.casefold() for x in paths)) and len(paths) > 0)
    files = dict(
        additions=[dict(path=p["path"], contents=p["content"]) for p in parts if p["content"]],
        deletions=[dict(path=p["path"]) for p in parts if not p["content"]],
    )
    return dict(
        path=paths,
        blob=[p["blob"] for p in parts],
        files=files,
        diff="\n".join(p["diff"] for p in parts),
        checks=[c for p in parts for c in p["checks"]],
    )


def matches(files, item):
    if isinstance(item["path"], str):
        return [(f["filename"], f["sha"]) for f in files] == [(item["path"], item["blob"])]
    return sorted((f["filename"], "" if f.get("status") == "removed" else f["sha"]) for f in files) == list(
        zip(item["path"], item["blob"])
    )

"""Pinned in-memory Git blobs. Never check out, import or execute repository code."""

import base64
import difflib
import hashlib
import re
import secrets
import time
from types import SimpleNamespace
from urllib.parse import quote
from aiohttp import web
from .agent_tasks import checked, valid_path, digest
from .github_recovery import recover
from .github_delivery import Delivery, group, WORKFLOW, check_workflow_paths, check_workflow_content
from .github_installation import Installation, check


def blob(data):
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def delta(path, before, after):
    old = "a/" + path if before is not None else "/dev/null"
    new = "b/" + path if after is not None else "/dev/null"
    return "".join(
        line if line.endswith("\n") else line + "\n\\ No newline\n"
        for line in difflib.unified_diff(
            (before or "").splitlines(True), (after or "").splitlines(True), old, new
        )
    )


class Workspace(Installation):
    def __init__(self, session, info, branch, sha):
        check(re.fullmatch("[a-f0-9]{40}", sha))
        self.session = session
        self.key = secrets.token_hex(16)
        self.repo = info["full_name"]
        self.base = "/repos/" + self.repo
        self.owner = str(info["owner"]["id"])
        self.number = str(info["id"])
        self.review = SimpleNamespace(commit=sha, branch=branch)
        a = session.accounts.agent
        self.db = a.db
        self.mode = a.mode
        # Requests survive a HEAD change. Each approval still binds the exact base and diff.
        self.scope = digest([a.jobs.pool.host, a.review.project, session.user, self.number, branch])
        self.tokens = {"read": session.access}
        if info.get("permissions", {}).get("push") is True and not info.get("archived"):
            self.tokens["contents"] = session.access
        self.delivery = Batch(self, self)
        self.changes = {}
        self.conflicts = {}
        self.entries = {}

    async def identify(self, client):
        info = await self.session.get(client, self.base)
        check(
            str(info["id"]) == self.number
            and info["full_name"] == self.repo
            and str(info["owner"]["id"]) == self.owner
        )
        if "contents" in self.tokens:
            check(info.get("permissions", {}).get("push") is True and not info.get("archived"))
        return dict(
            account=self.owner,
            repoId=self.number,
            repo=self.repo,
            permissions=list(self.tokens),
            user=self.session.user,
        )

    async def pin(self, d):
        self.session.accounts.check_epoch(self.session.epoch)
        check(self.session.expiry > time.monotonic() and self.session.epoch == d["epoch"])

    async def dispatch(self, d, client):
        return dict(tasks=[])

    async def head(self, client):
        ref = await self.session.get(client, self.base + "/branches/" + quote(self.review.branch, safe=""))
        check(ref["name"] == self.review.branch and re.fullmatch("[a-f0-9]{40}", ref["commit"]["sha"]))
        return ref["commit"]["sha"]

    async def index(self, client, sha):
        commit = await self.session.get(client, self.base + "/git/commits/" + sha)
        check(commit["sha"] == sha)
        tree = commit["tree"]["sha"]
        check(re.fullmatch("[a-f0-9]{40}", tree))
        data = await self.session.get(client, self.base + "/git/trees/" + tree + "?recursive=1")
        check(data["sha"] == tree and data["truncated"] is False)
        entries = {x["path"]: x for x in data["tree"]}
        check(len(entries) == len(data["tree"]))
        return entries

    async def read(self, client, path, entries):
        if path not in entries:
            return None
        row = entries[path]
        check(
            row["mode"] == "100644"
            and row["type"] == "blob"
            and row["size"] <= 24000
            and re.fullmatch("[a-f0-9]{40}", row["sha"])
        )
        data = await self.session.get(client, self.base + "/git/blobs/" + row["sha"])
        check(data["encoding"] == "base64")
        raw = base64.b64decode("".join(data["content"].split()), validate=True)
        check(blob(raw) == row["sha"] and len(raw) == row["size"])
        return checked(raw.decode())

    def summary(self):
        paths = sorted(
            k
            for k, v in self.entries.items()
            if valid_path(k) and v["mode"] == "100644" and v["size"] <= 24000
        )
        return dict(
            workspace=self.key,
            branch=self.review.branch,
            base=self.review.commit,
            repo=self.repo,
            paths=paths,
            changed=sorted(self.changes),
            conflicts=sorted(self.conflicts),
            writable="contents" in self.tokens,
        )

    async def link(self, client):
        a = self.session.accounts.agent
        self.delivery = Batch(self, self)
        return await self.delivery.call(
            dict(op="githubLink", epoch=self.session.epoch, project=a.review.project), client
        )

    async def open(self, client):
        check(await self.head(client) == self.review.commit)
        self.entries = await self.index(client, self.review.commit)
        linked = await self.link(client)
        return dict(**self.summary(), requests=linked["requests"])

    async def rebase(self, client):
        sha = await self.head(client)
        self.delivery.pending.clear()
        if sha != self.review.commit:
            entries = await self.index(client, sha)
            conflicts = {}
            changes = {}
            for path, (old, new) in self.changes.items():
                remote = await self.read(client, path, entries)
                if remote == new:
                    continue
                if old != remote or path in self.conflicts:
                    conflicts[path] = self.conflicts.get(path, old)
                changes[path] = (remote, new)
            check(await self.head(client) == sha)
            self.entries, self.conflicts, self.changes = entries, conflicts, changes
            self.review.commit = sha
            self.key = secrets.token_hex(16)
        linked = await self.link(client)
        return dict(**self.summary(), requests=linked["requests"])

    async def call(self, d, client):
        verb = d["verb"]
        await self.pin(d)
        if verb in ("diagnose", "correct"):
            return await recover(self, d, client)
        if verb == "download":
            return await self.delivery.call(
                dict(
                    op="githubDownload",
                    epoch=d["epoch"],
                    project=d["project"],
                    request=d["request"],
                    offset=d["offset"],
                ),
                client,
            )
        if verb == "refresh":
            return await self.rebase(client)
        if verb in ("open", "stage", "discard"):
            path = d["path"]
            check(valid_path(path) and path != "README.md")
            if verb == "discard":
                self.delivery.pending.clear()
                self.changes.pop(path, None)
                self.conflicts.pop(path, None)
                return self.summary()
            names = set(self.entries) | set(self.changes)
            for name in names:
                if name != path and (
                    name.casefold() == path.casefold()
                    or name.casefold().startswith(path.casefold() + "/")
                    or (
                        path.casefold().startswith(name.casefold() + "/")
                        and (
                            not path.startswith(name + "/")
                            or self.entries.get(name, {}).get("type") != "tree"
                        )
                    )
                ):
                    raise web.HTTPConflict()
            before = await self.read(client, path, self.entries)
            current = self.changes.get(path, (before, before))[1]
            version = digest([self.key, path, before, current, path in self.conflicts])
            if verb == "open":
                return dict(
                    path=path,
                    version=version,
                    source=current,
                    remote=before,
                    original=self.conflicts.get(path),
                    conflict=path in self.conflicts,
                )
            check(d["version"] == version and (path not in self.conflicts or d.get("resolve") is True))
            after = d["source"]
            check(after is None and before is not None or checked(after).strip())
            check(path in self.changes or len(self.changes) < 12)
            if after == before:
                self.changes.pop(path, None)
            else:
                self.changes[path] = (before, after)
            self.conflicts.pop(path, None)
            self.delivery.pending.clear()
            return self.summary()
        payload = dict(epoch=d["epoch"], project=d["project"])
        if verb == "preview":
            payload.update(
                op="githubPreview", id=sorted(self.changes), action="push", receipt=digest(self.changes)
            )
            self.delivery.client = client
        elif verb == "send":
            payload.update(op="githubSend", request=d["request"], push=d["push"], build=d["build"])
        elif verb == "status":
            payload.update(op="githubStatus", request=d["request"])
        else:
            raise web.HTTPForbidden()
        return await self.delivery.call(payload, client)


class Batch(Delivery):
    async def workflow(self, d):
        paths = [p for p in self.a.entries if p.startswith(".github/workflows/")]
        if not paths:
            return False
        check_workflow_paths(paths)
        for path in paths:
            content = await self.a.read(self.client, path, self.a.entries)
            check_workflow_content(path, content.encode())
        return True

    async def change(self, d):
        a = self.a
        check(
            not a.conflicts
            and a.changes
            and "contents" in a.tokens
            and d["id"] == sorted(a.changes)
            and d["receipt"] == digest(a.changes)
        )
        parts = []
        for path, (old, new) in a.changes.items():
            check(valid_path(path) and path != "README.md" and old != new)
            if new is not None:
                check(new.strip())
            raw = (new or "").encode()
            parts.append(
                dict(
                    path=path,
                    diff=delta(path, old, new),
                    checks=[],
                    blob=blob(raw) if new is not None else "",
                    content=base64.b64encode(raw).decode(),
                )
            )
        return group(parts)

"""Pinned, non-executable private workspace. SQLite snapshots are authoritative."""

import asyncio
import hashlib
import difflib
import json
import os
import re
import secrets
import time
from pathlib import Path
from aiohttp import web
from .agent_review import _files, _git
from .agent_planner import propose
from .agent_outputs import export_file, references


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def valid_path(path):
    if not isinstance(path, str) or not re.fullmatch(r"[a-zA-Z0-9_/-][a-zA-Z0-9_./-]{0,179}", path):
        return False
    return bool(list(_files(b"100644 blob x\t" + path.encode())))


def checked(text):
    if (
        not isinstance(text, str)
        or len(text.encode()) > 24000
        or re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\u202a-\u202e\u2066-\u2069]", text)
    ):
        raise web.HTTPBadRequest()
    return text


class AgentTasks:
    def __init__(self, review, jobs, notify=None):
        self.review, self.jobs = review, jobs
        self.notify = notify
        self.scope = digest([jobs.pool.host, review.root, review.project, review.branch, review.commit])
        self.mode = os.getenv("COLAB_AGENT_ACCESS", "off")
        self.db = jobs.db
        self.db.execute(
            "CREATE TABLE IF NOT EXISTS agent_tasks(scope TEXT,id TEXT,data TEXT,PRIMARY KEY(scope,id))"
        )
        self.db.execute(
            "CREATE TABLE IF NOT EXISTS agent_files(scope TEXT,path TEXT,data TEXT,rev INTEGER,PRIMARY KEY(scope,path))"
        )
        self.running = {}
        self.lock = asyncio.Lock()

    async def close(self):
        tasks = list(self.running.values())
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)

    def lookup(self, key):
        row = self.db.execute(
            "SELECT data FROM agent_tasks WHERE scope=? AND id=?", (self.scope, key)
        ).fetchone()
        return json.loads(row[0]) if row else None

    def save(self, task, status):
        task["status"] = status
        task["history"].append([status, int(time.time())])
        self.db.execute(
            "INSERT OR REPLACE INTO agent_tasks VALUES (?,?,?)", (self.scope, task["id"], json.dumps(task))
        )

    def result(self, task):
        if task["status"] == "pending" and (
            task["epoch"] != self.jobs.pool.epoch or time.time() >= task["expires"]
        ):
            with self.db:
                self.save(task, "expired")
        if task["status"] == "planning" and task["id"] not in self.running:
            with self.db:
                self.save(task, "interrupted")
        return {k: v for k, v in task.items() if k not in ("request", "before", "after", "epoch")}

    async def pin(self, d):
        review = self.review
        if self.mode not in ("read", "write") or d.get("project") != review.project:
            raise web.HTTPForbidden()
        epoch = self.jobs.pool.epoch
        await review.inspect(
            dict(project=review.project, epoch=d.get("epoch"), action="index", mode="review", query=""),
            epoch,
        )
        self._check_epoch(epoch)

    def _check_epoch(self, epoch):
        if epoch != self.jobs.pool.epoch:
            raise web.HTTPConflict()

    async def _scoped_source(self, path, epoch):
        data = await self.source(path)
        self._check_epoch(epoch)
        return data

    async def source(self, path):
        row = self.db.execute(
            "SELECT data,rev FROM agent_files WHERE scope=? AND path=?", (self.scope, path)
        ).fetchone()
        if row:
            return row
        root = Path(self.review.root)
        raw = await _git(root, "ls-tree", "-z", self.review.commit, "--", path)
        if not raw:
            # A new file must not shadow another file, Git link, or a directory.
            parents = [str(parent) for parent in Path(path).parents if parent != Path(".")]
            if parents:
                entries = await _git(root, "ls-tree", "-z", self.review.commit, "--", *parents)
                if any(entry and not entry.startswith(b"040000 tree ") for entry in entries.split(b"\0")):
                    raise web.HTTPForbidden()
            for (existing,) in self.db.execute(
                "SELECT path FROM agent_files WHERE scope=? AND data IS NOT NULL", (self.scope,)
            ):
                if existing in parents or existing.startswith(path + "/"):
                    raise web.HTTPForbidden()
            return None, 0
        if list(_files(raw)) != [path]:
            raise web.HTTPForbidden()
        oid = raw.split(b"\t")[0].split()[-1].decode()
        try:
            return checked((await _git(root, "cat-file", "blob", oid)).decode()), 0
        except UnicodeError:
            raise web.HTTPBadRequest()

    def preview(self, t, after, model):
        before = t["before"]
        if not checked(after).strip() or before == after:
            raise web.HTTPUnprocessableEntity()
        path = t["path"]
        lines = lambda s: (s or "").splitlines(keepends=True)
        t.update(
            after=after,
            model=model,
            action="create" if before is None else "write",
            diff="".join(
                x if x.endswith("\n") else x + "\n\\ No newline\n"
                for x in difflib.unified_diff(
                    lines(before),
                    lines(after),
                    fromfile="/dev/null" if before is None else "a/" + path,
                    tofile="b/" + path,
                )
            ),
            expires=int(time.time()) + 900,
        )
        t["approval"] = digest([self.scope, t, secrets.token_hex(16)])
        self.save(t, "pending")

    async def plan(self, t, client, instruction):
        try:
            seen = set()
            t["checks"] = []
            for attempt in range(2):
                self._check_epoch(t["epoch"])
                if self.mode != "write":
                    raise web.HTTPForbidden()
                text, model = await propose(self.jobs, client, t["path"], t["before"] or "", instruction)
                # A provider may complete after task.cancel(). Never resurrect a closed task.
                if self.lookup(t["id"])["status"] != "planning":
                    return
                self._check_epoch(t["epoch"])
                if self.mode != "write":
                    raise web.HTTPForbidden()
                fingerprint = digest(checked(text))
                if fingerprint in seen:
                    raise web.HTTPUnprocessableEntity()
                seen.add(fingerprint)
                if t["path"].endswith(".py"):
                    try:
                        compile(text, "<proposal>", "exec", dont_inherit=True)
                    except SyntaxError as exc:
                        t["checks"].append(dict(check="python-ast", ok=False, line=exc.lineno))
                        if attempt or len(instruction) > 1350:
                            raise web.HTTPUnprocessableEntity()
                        instruction += f"\nThe previous proposal failed Python syntax validation at line {exc.lineno}. Return a different, complete valid file."
                        continue
                    t["checks"].append(dict(check="python-ast", ok=True))
                with self.db:
                    self.preview(t, text, model)
                if self.notify is not None:
                    self.notify("review")
                return
        except (Exception, asyncio.CancelledError) as exc:
            if self.lookup(t["id"])["status"] == "planning":
                t["error"] = exc.status if isinstance(exc, web.HTTPException) else 502
                with self.db:
                    self.save(t, "failed")
                if self.notify is not None:
                    self.notify("failed")
        finally:
            self.running.pop(t["id"], None)

    async def handle(self, d, client):
        async with asyncio.timeout(12):
            async with self.lock:
                await self.pin(d)
                return await self.dispatch(d, client)

    async def dispatch(self, d, client, *, repair=None):
        op = d.get("op")
        fields = {
            "read": {"path"},
            "list": set(),
            "plan": {"id", "path", "content", "instruction", "base"},
            "status": {"id"},
            "cancel": {"id"},
            "apply": {"id", "approval"},
            "undo": {"id", "receipt"},
            "export": {"id", "receipt"},
        }
        if not isinstance(op, str) or op not in fields or set(d) != fields[op] | {"project", "epoch", "op"}:
            raise web.HTTPForbidden()
        meta = dict(project=self.review.project, commit=self.review.commit, branch=self.review.branch)
        if op == "list":
            rows = self.db.execute(
                "SELECT data FROM agent_tasks WHERE scope=? ORDER BY rowid DESC LIMIT 20", (self.scope,)
            )
            return dict(
                **meta,
                tasks=[
                    {k: t[k] for k in ("id", "path", "status")}
                    for t in (self.result(json.loads(row[0])) for row in rows.fetchall())
                ],
            )
        if op in ("read", "plan"):
            path = d["path"]
            if not valid_path(path):
                raise web.HTTPForbidden()
            before, rev = await self._scoped_source(path, d["epoch"])
            base = digest([self.scope, path, before, rev])
            if op == "read":
                return dict(
                    **meta, path=path, source=before, base=base, revision=rev, lines=references(before)
                )
        key = d.get("id")
        if not isinstance(key, str) or not re.fullmatch("[0-9a-f]{32}", key):
            raise web.HTTPBadRequest()
        t = self.lookup(key)
        if op == "status" and t:
            return self.result(t)
        if self.mode != "write":
            raise web.HTTPForbidden()
        if op == "plan":
            if t:
                if t["request"] != digest(d):
                    raise web.HTTPConflict()
                return self.result(t)
            if base != d["base"]:
                raise web.HTTPConflict()
            instruction = checked(d["instruction"])
            if not isinstance(d["content"], str) or bool(instruction) == bool(d["content"]):
                raise web.HTTPBadRequest()
            t = dict(
                **meta,
                id=key,
                path=path,
                request=digest(d),
                base=base,
                epoch=d["epoch"],
                before=before,
                history=[],
                revision=rev,
                lines=references(before),
            )
            with self.db:
                if repair:
                    job, attempt, checks, fingerprint = repair
                    if fingerprint:
                        self.db.execute("INSERT INTO corrections VALUES (?,?)", (self.scope, fingerprint))
                    t.update(job=job, checks=checks)
                    self.db.execute("INSERT INTO repairs VALUES (?,?,?)", (self.scope, job, attempt))
                if instruction:
                    if self.running:
                        raise web.HTTPTooManyRequests()
                    self.save(t, "planning")
                else:
                    self.preview(t, d["content"], "manual")
            if instruction:
                self.running[key] = asyncio.create_task(self.plan(t, client, instruction))
            return self.result(t)
        if not t:
            raise web.HTTPNotFound()
        if op == "cancel":
            if t["status"] in ("pending", "planning"):
                with self.db:
                    self.save(t, "cancelled")
                if key in self.running:
                    self.running[key].cancel()
                    await asyncio.gather(self.running[key], return_exceptions=True)
                    self.running.pop(key, None)
            return self.result(t)
        if op == "export":
            if t["status"] != "applied" or t["receipt"] != d["receipt"]:
                raise web.HTTPForbidden()
            if await self._scoped_source(t["path"], d["epoch"]) != (t["after"], t["revision"] + 1):
                raise web.HTTPConflict()
            try:
                output = export_file(self.review, t)
            except OSError:
                raise web.HTTPServiceUnavailable()
            if t.get("output") != output:
                with self.db:
                    t["output"] = output
                    self.save(t, "applied")
            return self.result(t)
        if op not in ("apply", "undo"):
            raise web.HTTPForbidden()
        undo = op == "undo"
        auth = "receipt" if undo else "approval"
        if not t.get(auth) or d[auth] != t[auth]:
            raise web.HTTPForbidden()
        final = "restored" if undo else "applied"
        if t["status"] == final:
            return self.result(t)
        if t["status"] != ("applied" if undo else "pending"):
            raise web.HTTPConflict()
        if not undo and (t["epoch"] != d["epoch"] or time.time() >= t["expires"]):
            raise web.HTTPConflict()
        path = t["path"]
        current, rev = await self._scoped_source(path, d["epoch"])
        if not undo and (time.time() >= t["expires"] or self.jobs.pool.epoch != t["epoch"]):
            raise web.HTTPConflict()
        if rev != t["revision"] + int(undo) or current != t["after" if undo else "before"]:
            raise web.HTTPConflict()
        with self.db:
            self.db.execute(
                "INSERT OR REPLACE INTO agent_files VALUES (?,?,?,?)",
                (self.scope, path, t["before" if undo else "after"], rev + 1),
            )
            if not undo:
                t["receipt"] = digest([self.scope, t["approval"], rev + 1])
            self.save(t, final)
        return self.result(t)

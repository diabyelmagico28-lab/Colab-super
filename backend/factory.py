"""Approved template creation in a private, separate folder. No CI mutations."""

import asyncio
import secrets
import json
import re
import os
from pathlib import Path
import tempfile
import time
from aiohttp import web
from .factory_templates import preflight
from .repair_checks import fix_dart
from .factory_ci import fetch, diagnoses, fix_python
from .agent_tasks import digest
from .github_installation import Installation
from .github_delivery import Delivery
from .github_account import Accounts
from .logic_repair import repair
from .isolated_repair import Blocked, repair_snapshot, validate_selection
from .agent_planner import propose_bundle


class Factory:
    def __init__(self, agent):
        self.a = agent
        self.pending = {}
        self.github = Installation()
        self.delivery = Delivery(agent, self.github)
        self.accounts = Accounts(agent)
        self.a.db.execute(
            "CREATE TABLE IF NOT EXISTS complex_reports(scope TEXT,id TEXT,created INTEGER,data TEXT,PRIMARY KEY(scope,id))"
        )
        self.a.db.execute(
            "CREATE TABLE IF NOT EXISTS corrections(scope TEXT, fingerprint TEXT, PRIMARY KEY(scope,fingerprint))"
        )
        self.root = os.getenv("COLAB_FACTORY_ROOT", "")
        self.repo = os.getenv("COLAB_GITHUB_REPO", "")
        self.token = os.getenv("COLAB_GITHUB_READ_TOKEN", "")
        self.a.db.execute(
            "CREATE TABLE IF NOT EXISTS repairs(scope TEXT,job TEXT,attempt TEXT,PRIMARY KEY(scope,job,attempt))"
        )

    async def handle(self, d, client):
        a = self.a
        op = d.get("op")
        if op == "complex":
            return await self.complex(d, client)
        if op == "complexReport":
            return await self.complex_report(d)
        if isinstance(op, str) and op.startswith("github"):
            async with asyncio.timeout(30), a.lock:
                if op in ("githubDevice", "githubAccount", "githubLogic", "githubPat"):
                    if (
                        a.mode != "write"
                        or d.get("project") != a.review.project
                        or not a.review.project
                        or d.get("epoch") != a.jobs.pool.epoch
                    ):
                        raise web.HTTPForbidden()
                    if op == "githubLogic":
                        result = await asyncio.to_thread(repair, d.get("source"), d.get("examples"))
                        if d["epoch"] != a.jobs.pool.epoch or d["project"] != a.review.project or a.mode != "write":
                            raise web.HTTPConflict()
                        return result
                    return await self.accounts.call(d, client)
                await a.pin(d)
                return await self.delivery.call(d, client)
        fields = {
            "preview": {"kind", "name"},
            "create": {"kind", "name", "approval"},
            "auto": {"job", "repo"},
            "inspect": {"job", "repo"},
            "suggest": {"job", "repo", "path", "line"},
            "repair": {"job", "repo", "path", "line"},
        }
        if not isinstance(op, str) or op not in fields or set(d) != fields[op] | {"epoch", "project", "op"}:
            raise web.HTTPForbidden()
        async with asyncio.timeout(30):
            await a.pin(d)
            if op in ("preview", "create"):
                return self.template(d)
            if d["repo"] != self.repo:
                raise web.HTTPForbidden()
            if op != "inspect" and a.mode != "write":
                raise web.HTTPForbidden()
            if op not in ("auto", "inspect"):
                previous = self.previous(d)
                if previous:
                    return previous
            log = await fetch(client, self.repo, d["job"], a.review.branch, a.review.commit, self.token)
            issues = diagnoses(log)
            if op == "inspect":
                return dict(issues=issues, commit=a.review.commit, branch=a.review.branch, repo=self.repo)
            if op != "auto":
                if type(d["line"]) is not int or dict(path=d["path"], line=d["line"]) not in issues:
                    raise web.HTTPForbidden()
                return await self.prepare(d, client)
            # Only deterministic, locally checkable corrections. Do not apply them.
            results = []
            considered = set()
            for issue in issues:
                path = issue["path"]
                if not path.endswith((".dart", ".py")) or path in considered:
                    continue
                if len(considered) >= 2:
                    break
                considered.add(path)
                try:
                    plan = await self.prepare(dict(d, op="repair", **issue), client)
                    results.append(dict(**issue, id=plan["id"], status=plan["status"]))
                except (
                    web.HTTPUnprocessableEntity,
                    web.HTTPServiceUnavailable,
                    web.HTTPTooManyRequests,
                    web.HTTPConflict,
                    web.HTTPForbidden,
                ) as exc:
                    results.append(dict(**issue, status="blocked", code=exc.status))
            return dict(
                repo=self.repo,
                job=d["job"],
                commit=a.review.commit,
                branch=a.review.branch,
                results=results,
            )

    async def complex(self, d, client):
        """Explicit local multi-file test-driven proposal, never applied."""
        required = {"op", "project", "epoch", "sources", "tests"}
        if not required <= set(d) or set(d) - required - {"verificationTests"}:
            raise web.HTTPForbidden()
        verification_tests = d.get("verificationTests", [])
        a = self.a
        if os.getenv("COLAB_AGENT_COMPLEX_REPAIR") != "1" or a.mode != "write":
            raise web.HTTPForbidden()
        try:
            attempts = int(os.getenv("COLAB_AGENT_REPAIR_ATTEMPTS", "3"))
            if not 1 <= attempts <= 3:
                raise ValueError()
            validate_selection(d["sources"], d["tests"], verification_tests)
        except (Blocked, ValueError):
            raise web.HTTPBadRequest() from None
        meta = dict(project=d["project"], epoch=d["epoch"], commit=a.review.commit, branch=a.review.branch)
        if a.lock.locked():
            raise web.HTTPTooManyRequests()
        async with a.lock:
            try:
                async with asyncio.timeout(29):
                    await a.pin(d)
                    snapshot = {}
                    for path in d["sources"] + d["tests"] + verification_tests:
                        text, revision = await a._scoped_source(path, d["epoch"])
                        if text is None or revision:
                            raise web.HTTPConflict()
                        snapshot[path] = text

                    async def proposal(files, tests, diagnosis):
                        await a.pin(d)
                        if a.mode != "write":
                            raise web.HTTPForbidden()
                        try:
                            async with asyncio.timeout(12):
                                return await propose_bundle(a.jobs, client, files, tests, diagnosis)
                        except TimeoutError:
                            raise Blocked("proposal_timeout") from None
                        except web.HTTPException:
                            raise Blocked("proposal_unavailable") from None

                    report = await repair_snapshot(snapshot, d["sources"], d["tests"],
                                                   proposal, max_attempts=attempts, verification_tests=verification_tests)
                    await a.pin(d)
                    if a.mode != "write":
                        raise web.HTTPForbidden()
                    # Not an apply receipt or GitHub approval.
                    return self._complex_result(meta, report)
            except TimeoutError:
                if a.mode != "write" or a.jobs.pool.epoch != d["epoch"]:
                    raise web.HTTPConflict() from None
                return self._complex_result(meta, dict(status="blocked", reason="deadline",
                                                       baseline=None, attempts=[], diff={}))

    def _complex_result(self, meta, report):
        if report["status"] != "blocked":
            return dict(**meta, **report)
        # The engine returns only typed counts, bounded pinned locations and
        # enumerated reason codes on failure; never persist a diff or source.
        data = {k: report[k] for k in ("status", "reason", "baseline", "attempts", "verificationBaseline")
                if k in report}
        encoded = json.dumps(data, ensure_ascii=True)
        if len(encoded.encode()) > 16000:
            raise web.HTTPRequestEntityTooLarge(max_size=16000, actual_size=len(encoded.encode()))
        key = secrets.token_hex(16)
        cutoff = int(time.time()) - 86400
        with self.a.db:
            self.a.db.execute("DELETE FROM complex_reports WHERE created<?", (cutoff,))
            self.a.db.execute("INSERT INTO complex_reports VALUES (?,?,?,?)",
                              (self.a.scope, key, int(time.time()), encoded))
            self.a.db.execute(
                "DELETE FROM complex_reports WHERE scope=? AND rowid NOT IN "
                "(SELECT rowid FROM complex_reports WHERE scope=? ORDER BY rowid DESC LIMIT 20)",
                (self.a.scope, self.a.scope))
            self.a.db.execute("DELETE FROM complex_reports WHERE rowid NOT IN (SELECT rowid FROM complex_reports ORDER BY rowid DESC LIMIT 200)")
        return dict(**meta, **report, reportId=key)

    async def complex_report(self, d):
        if set(d) != {"op", "project", "epoch", "id"} or not isinstance(d["id"], str) or not re.fullmatch(r"[0-9a-f]{32}", d["id"]):
            raise web.HTTPBadRequest()
        if os.getenv("COLAB_AGENT_COMPLEX_REPAIR") != "1":
            raise web.HTTPForbidden()
        a = self.a
        async with asyncio.timeout(12), a.lock:
            await a.pin(d)
            row = a.db.execute("SELECT data FROM complex_reports WHERE scope=? AND id=? AND created>=?",
                               (a.scope, d["id"], int(time.time()) - 86400)).fetchone()
            if not row:
                raise web.HTTPNotFound()
            return dict(project=d["project"], epoch=d["epoch"], commit=a.review.commit,
                        branch=a.review.branch, reportId=d["id"], diff={}, **json.loads(row[0]))

    def previous(self, d):
        attempt = digest([self.a.scope, self.repo, d["job"], d["path"], d["line"], d["op"]])
        prior = self.a.lookup(attempt[:32])
        if prior:
            if not self.a.db.execute(
                "SELECT 1 FROM repairs WHERE scope=? AND job=? AND attempt=?",
                (self.a.scope, d["job"], attempt),
            ).fetchone():
                raise web.HTTPConflict()
            return self.a.result(prior)
        return None

    async def prepare(self, d, client):
        a = self.a
        async with a.lock:
            await a.pin(d)
            path = d["path"]
            previous = self.previous(d)
            if previous:
                return previous
            attempt = digest([a.scope, self.repo, d["job"], path, d["line"], d["op"]])
            if (
                a.db.execute(
                    "SELECT count(*) FROM repairs WHERE scope=? AND job=?", (a.scope, d["job"])
                ).fetchone()[0]
                >= 2
            ):
                raise web.HTTPTooManyRequests()
            read = await a.dispatch(
                dict(project=d["project"], epoch=d["epoch"], op="read", path=path), client
            )
            if (
                not read["source"]
                or read["revision"]
                or not 1 <= d["line"] <= len(read["source"].splitlines())
            ):
                raise web.HTTPConflict()
            instruction = ""
            replacement = ""
            checks = []
            if d["op"] == "suggest":
                instruction = (
                    f"Propose a minimal correction at line {d['line']} highlighted by CI. "
                    "Preserve the public interface and tests. If unsure leave the file unchanged."
                )
            elif path.endswith(".py"):
                replacement = fix_python(read["source"], d["line"])
                checks = [dict(check="python-ast", ok=True)]
            elif path.endswith(".dart"):
                replacement = await fix_dart(read["source"], d["line"])
                checks = [dict(check="dart-parse", ok=True)]
            else:
                raise web.HTTPForbidden()
            await a.pin(d)
            fingerprint = digest([self.repo, path, read["base"], replacement]) if replacement else None
            if (
                fingerprint
                and a.db.execute(
                    "SELECT 1 FROM corrections WHERE scope=? AND fingerprint=?", (a.scope, fingerprint)
                ).fetchone()
            ):
                raise web.HTTPConflict()
            return await a.dispatch(
                dict(
                    project=d["project"],
                    epoch=d["epoch"],
                    op="plan",
                    path=path,
                    base=read["base"],
                    content=replacement,
                    instruction=instruction,
                    id=attempt[:32],
                ),
                client,
                repair=(d["job"], attempt, checks, fingerprint),
            )

    def template(self, d):
        a = self.a
        report = preflight(d["kind"], d["name"])
        root = Path(self.root)
        configured = (
            root.is_absolute()
            and root.resolve() == root
            and root.is_dir()
            and not root.is_relative_to(Path(a.review.root))
            and a.mode == "write"
        )
        folder_id = digest([a.scope, self.root, d["kind"], d["name"], report["hash"]])
        now = time.time()
        self.pending = {key: value for key, value in self.pending.items() if value[2] > now}
        if d["op"] == "preview":
            if len(self.pending) >= 128:
                raise web.HTTPTooManyRequests()
            approval = secrets.token_hex(32)
            self.pending[approval] = (folder_id, d["epoch"], now + 900)
            return dict(
                **report,
                approval=approval,
                folder=folder_id,
                configured=configured,
                commit=a.review.commit,
                branch=a.review.branch,
            )
        approval = d["approval"]
        if (
            not configured
            or not isinstance(approval, str)
            or self.pending.get(approval, ())[:2] != (folder_id, d["epoch"])
        ):
            raise web.HTTPForbidden()
        folder = root / folder_id
        if folder.is_symlink():
            raise web.HTTPConflict()
        if not folder.exists():
            with tempfile.TemporaryDirectory(dir=root) as tmp:
                work = Path(tmp) / "app"
                for name, content in report["files"].items():
                    file = work / name
                    file.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                    file.write_text(content, encoding="utf-8")
                work.rename(folder)
        if folder.is_symlink() or not folder.is_dir():
            raise web.HTTPConflict()
        if {str(f.relative_to(folder)) for f in folder.rglob("*") if not f.is_dir() or f.is_symlink()} != set(
            report["files"]
        ):
            raise web.HTTPConflict()
        for name, content in report["files"].items():
            f = folder / name
            if f.resolve() != f or not f.is_file() or f.read_bytes() != content.encode():
                raise web.HTTPConflict()
        return dict(folder=folder_id, hash=report["hash"], created=True)

import unittest
from unittest.mock import AsyncMock, patch
from aiohttp import web
from backend.tests import test_agent_tasks as suite
from backend.factory import Factory
from backend.factory_ci import fix_python, diagnoses


class Protection(unittest.IsolatedAsyncioTestCase):
    asyncSetUp = suite.Tasks.asyncSetUp
    req = suite.Tasks.req

    def test_dont_report_invalid_python_as_repaired(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            fix_python("if x\n    return 1", 1)

    def test_hide_credential_like_paths(self):
        self.assertEqual([], diagnoses("lib/ghp_" + "a" * 36 + ".dart:1: error"))

    async def test_no_repeated_correction_across_jobs(self):
        f = Factory(self.a)
        f.repo = "org/test"
        d = dict(project="A", epoch=self.a.jobs.pool.epoch, op="auto", repo=f.repo)
        with patch("backend.factory.fetch", AsyncMock(return_value="broken.py:1: error")), patch.object(
            self.a, "source", AsyncMock(return_value=("if True\n    pass", 0))
        ):
            one = await f.handle(dict(d, job="1"), None)
            self.assertEqual(one["results"][0]["status"], "pending")
            two = await f.handle(dict(d, job="2"), None)
            self.assertEqual(two["results"][0]["status"], "blocked")
            self.assertEqual(len((await self.req("list"))["tasks"]), 1)

    async def test_dangling_template_target(self):
        f = Factory(self.a)
        folder = self.root.parent / (self.root.name + "-out")
        folder.mkdir()
        self.addCleanup(folder.rmdir)
        f.root = str(folder)
        d = dict(project="A", epoch=self.a.jobs.pool.epoch, name="demo", kind="flutter")
        p = await f.handle(dict(d, op="preview"), None)
        alias = folder / p["folder"]
        alias.symlink_to(folder / "missing")
        self.addCleanup(alias.unlink)
        with self.assertRaises(web.HTTPConflict):
            await f.handle(dict(d, op="create", approval=p["approval"]), None)

    async def test_link_requires_installation_not_just_session(self):
        with patch.dict("os.environ", COLAB_GITHUB_REPO="org/test", COLAB_GITHUB_READ_TOKEN="fixture"):
            f = Factory(self.a)
            with self.assertRaises(web.HTTPServiceUnavailable):
                await f.handle(dict(project="A", epoch=self.a.jobs.pool.epoch, op="githubLink"), None)


import asyncio
import base64
import hashlib
import io
import os
import zipfile
from pathlib import Path
from backend.github_installation import Installation


def archive(sha, corrupt=False, *, runner=b"fixture"):
    buf = io.BytesIO()
    name = "ColabSuper-unsigned.ipa"
    inner = io.BytesIO()
    with zipfile.ZipFile(inner, "w") as ipa:
        ipa.writestr("Payload/Runner.app/Info.plist", b"fixture")
        ipa.writestr("Payload/Runner.app/Runner", runner)
    data = inner.getvalue()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr(name, data)
        z.writestr(
            name + ".sha256", ("0" * 64 if corrupt else hashlib.sha256(data).hexdigest()) + "  " + name
        )
        z.writestr("source-commit.txt", sha)
    return buf.getvalue()


class FakeGitHub:
    def __init__(self, head):
        self.base = self.head = head
        self.owner = 17
        self.commits = self.dispatches = self.runs = 0
        self.lost = self.before = self.wrong = self.expired = self.corrupt = False
        self.event = "push"
        self.steps = [
            "Verify server, launchers and integration prerequisites",
            "Run unit and widget tests",
            "Build unsigned iOS app",
            "Upload IPA artifact",
        ]

    async def request(self, client, path, role="read", method="GET", body=None, archive=False):
        repo = dict(id=22, full_name="lab/fixture", owner=dict(login="lab", id=self.owner))
        if path == "/installation/repositories":
            return dict(total_count=1, repositories=[repo])
        if path == "/installation/token":
            return {}
        if path.endswith("/branches/main"):
            return dict(name="main", commit=dict(sha=self.head))
        if path == "/graphql":
            assert method == "POST" and role == "contents"
            if self.before:
                raise TimeoutError()
            data = body["variables"]["input"]
            assert data["expectedHeadOid"] == self.head and data["branch"]["branchName"] == "main"
            self.file = data["fileChanges"]["additions"][0]
            self.message = data["message"]["headline"]
            self.commits += 1
            self.runs += 1
            self.head = "d" * 40
            if self.lost:
                raise TimeoutError()
            return dict(data=dict(createCommitOnBranch=dict(commit=dict(oid=self.head))))
        if path.endswith("/dispatches"):
            assert role == "actions" and body == {"ref": "main"}
            self.event = "workflow_dispatch"
            self.dispatches += 1
            self.runs += 1
            if self.lost:
                raise TimeoutError()
            return dict(workflow_run_id=42)
        if "/commits/" in path:
            return dict(
                sha=self.head,
                parents=[dict(sha=self.base)],
                commit=dict(message=self.message),
                files=[dict(filename=self.file["path"], sha=blob(base64.b64decode(self.file["contents"])))],
            )
        run = dict(
            id=42,
            repository=repo,
            head_repository=repo,
            head_branch="main",
            head_sha="e" * 40 if self.wrong else self.head,
            event=self.event,
            path=".github/workflows/build-ipa.yml",
            status="completed",
            conclusion="success",
            run_attempt=1,
        )
        if "/runs?" in path:
            return dict(total_count=1, workflow_runs=[run])
        if path.endswith("/runs/42"):
            return run
        if path.endswith("/jobs"):
            return dict(
                total_count=1,
                jobs=[
                    dict(
                        id=43,
                        name="build_ios_ipa",
                        head_branch="main", run_attempt=1, status="completed",
                        run_id=42,
                        head_sha=self.head,
                        conclusion="success",
                        steps=[dict(name=n, conclusion="success") for n in self.steps],
                    )
                ],
            )
        data = globals()["archive"](self.head, self.corrupt)
        if path.endswith("/artifacts"):
            return dict(
                total_count=1,
                artifacts=[
                    dict(
                        id=44,
                        name="ColabSuper-unsigned-ipa",
                        workflow_run=dict(id=42, repository_id=22, head_branch="main", head_sha=self.head),
                        expired=self.expired,
                        expires_at="2099-01-01T00:00:00Z",
                        digest="sha256:" + hashlib.sha256(data).hexdigest(),
                    )
                ],
            )
        if path.endswith("/44/zip") and archive:
            return data
        raise AssertionError(path)


def blob(data):
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def setup(root, git):
    path = Path(".github/workflows/build-ipa.yml")
    (root / path).parent.mkdir(parents=True)
    (root / path).write_bytes(path.read_bytes())
    git("add", str(path))
    git("commit", "-qm", "workflow fixture")
    return dict(
        COLAB_AGENT_ACCESS="write",
        COLAB_GITHUB_REPO="lab/fixture",
        COLAB_GITHUB_OWNER_ID="17",
        COLAB_GITHUB_REPO_ID="22",
        COLAB_GITHUB_APP_READ="reader",
        COLAB_GITHUB_APP_CONTENTS="writer",
        COLAB_GITHUB_APP_ACTIONS="runner",
    )


class Delivery(unittest.IsolatedAsyncioTestCase):
    req = suite.Tasks.req
    plan = suite.Tasks.plan

    async def asyncSetUp(self):
        await suite.Tasks.asyncSetUp(self)
        self.enterContext(patch.dict(os.environ, setup(self.root, self.git)))
        from backend.agent_tasks import AgentTasks

        self.a.review.commit = self.git("rev-parse", "HEAD")
        self.a = AgentTasks(self.a.review, self.a.jobs)
        self.fake = FakeGitHub(self.a.review.commit)
        self.enterContext(patch.object(Installation, "request", self.fake.request))
        self.f = Factory(self.a)
        t = await self.plan()
        self.task = await self.req("apply", id=self.key, approval=t["approval"])

    async def gh(self, verb, **kw):
        return await self.f.handle(
            dict(project="A", epoch=self.a.jobs.pool.epoch, op="github" + verb, **kw), None
        )

    async def preview(self, mode="push"):
        await self.gh("Link")
        p = await self.gh(
            "Preview",
            action=mode,
            id=self.key if mode == "push" else "",
            receipt=self.task["receipt"] if mode == "push" else "",
        )
        return {k: p[k] for k in ("request", "push", "build")}

    async def test_lost_push_restart_exactly_once(self):
        grant = await self.preview()
        self.fake.lost = True
        first = await self.gh("Send", **grant)
        self.assertEqual(first["state"], "uncertain")
        self.a.jobs.pool.epoch = "restart"
        self.f = Factory(self.a)
        link = await self.gh("Link")
        self.assertEqual(link["requests"], [grant["request"]])
        result = await self.gh("Status", request=grant["request"])
        self.assertEqual(result["state"], "success")
        self.assertEqual(result["sha"], self.fake.head)
        self.assertEqual((self.fake.commits, self.fake.runs, self.fake.dispatches), (1, 1, 0))
        data = await self.gh("Download", request=grant["request"], offset=0)
        self.assertEqual(hashlib.sha256(base64.b64decode(data["bytes"])).hexdigest(), data["sha256"])

    async def test_two_consents_and_racing_clicks(self):
        g = await self.preview()
        with self.assertRaises(web.HTTPForbidden):
            await self.gh("Send", **dict(g, build=""))
        await asyncio.gather(self.gh("Send", **g), self.gh("Send", **g))
        self.assertEqual((self.fake.commits, self.fake.runs, self.fake.dispatches), (1, 1, 0))

    async def test_undo_invalidates(self):
        g = await self.preview()
        await self.req("undo", id=self.key, receipt=self.task["receipt"])
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Send", **g)
        self.assertEqual(self.fake.commits, 0)

    async def test_changed_owner_or_ref(self):
        g = await self.preview()
        self.fake.owner = 99
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Send", **g)
        self.fake.owner = 17
        self.fake.head = "b" * 40
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Send", **g)
        self.assertEqual(self.fake.commits, 0)

    async def test_lost_before_accept(self):
        g = await self.preview()
        self.fake.before = True
        await self.gh("Send", **g)
        self.fake.before = False
        self.assertEqual((await self.gh("Send", **g))["state"], "uncertain")
        self.assertEqual(self.fake.commits, 0)

    async def test_dispatch_lost_is_not_latest_run(self):
        g = await self.preview("dispatch")
        self.fake.lost = True
        for _ in range(2):
            self.assertEqual((await self.gh("Send", **g))["state"], "uncertain")
        self.assertEqual(self.fake.dispatches, 1)

    async def test_dispatch_200_wrong_sha(self):
        g = await self.preview("dispatch")
        self.assertEqual((await self.gh("Send", **g))["run"], 42)
        self.fake.wrong = True
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Status", request=g["request"])

    async def test_no_untrusted_ipa(self):
        g = await self.preview()
        await self.gh("Send", **g)
        for attr in ["expired", "corrupt", "wrong"]:
            setattr(self.fake, attr, True)
            with self.assertRaises(web.HTTPConflict):
                await self.gh("Download", request=g["request"], offset=0)
            setattr(self.fake, attr, False)
        self.fake.steps.pop(1)
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Download", request=g["request"], offset=0)

    async def test_switched_account_revokes_existing_grant(self):
        g = await self.preview()
        self.fake.owner = 88
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Send", **g)
        self.fake.owner = 17
        await self.gh("Link")
        with self.assertRaises(web.HTTPForbidden):
            await self.gh("Send", **g)
        self.assertEqual(self.fake.commits, 0)

    async def test_hidden_extra_workflow_blocks_preview(self):
        (self.root / ".github/workflows/other.yml").write_text("on: push")
        self.git("add", ".github")
        self.git("commit", "-qm", "another workflow")
        self.fake.head = self.a.review.commit = self.git("rev-parse", "HEAD")
        with self.assertRaises(web.HTTPConflict):
            await self.preview()

    async def test_dispatch_does_not_rebuild_auto_push(self):
        g = await self.preview()
        await self.gh("Send", **g)
        self.git("commit", "--allow-empty", "-qm", "simulate new pin")
        self.fake.head = self.a.review.commit = self.git("rev-parse", "HEAD")
        self.a.db.execute("UPDATE deliveries SET data=json_set(data,'$.sha',?)", (self.fake.head,))
        self.a.db.commit()
        with self.assertRaises(web.HTTPConflict):
            await self.preview("dispatch")

    async def test_revocation_requires_verified_link(self):
        with self.assertRaises(web.HTTPForbidden):
            await self.gh("Unlink")

    async def test_expired_approval_no_effect(self):
        g = await self.preview()
        with patch("backend.github_delivery.time.time", return_value=5000000000):
            with self.assertRaises(web.HTTPConflict):
                await self.gh("Send", **g)
        self.assertEqual(self.fake.commits, 0)

    async def test_revoke_disconnect(self):
        g = await self.preview()
        self.assertTrue((await self.gh("Unlink"))["revoked"])
        with self.assertRaises(web.HTTPServiceUnavailable):
            await self.gh("Send", **g)

    async def test_tamper_and_duplicate_preview(self):
        g = await self.preview()
        h = await self.preview()
        with self.assertRaises(web.HTTPForbidden):
            await self.gh("Send", **dict(h, push=g["push"]))
        await self.gh("Send", **g)
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Send", **h)
        self.assertEqual(self.fake.commits, 1)

    async def test_moved_head_permanently_voids_approval(self):
        g = await self.preview()
        self.fake.head = "c" * 40
        with self.assertRaises(web.HTTPConflict):
            await self.gh("Send", **g)
        self.fake.head = self.fake.base
        with self.assertRaises(web.HTTPForbidden):
            await self.gh("Send", **g)
        self.assertEqual(self.fake.commits, 0)

    async def test_explicit_provider_denial_is_visible(self):
        g = await self.preview()
        original = self.fake.request
        calls = []

        async def denied(client, path, *args, **kw):
            if path == "/graphql":
                calls.append(path)
                raise web.HTTPForbidden()
            return await original(client, path, *args, **kw)

        with patch.object(self.f.github, "request", denied):
            for _ in range(2):
                result = await self.gh("Send", **g)
                self.assertEqual((result["state"], result["reason"]), ("rejected", 403))
        self.assertEqual(len(calls), 1)

    async def test_foreign_artifact_metadata(self):
        g = await self.preview()
        await self.gh("Send", **g)
        original = self.fake.request

        async def foreign(client, path, *args, **kw):
            result = await original(client, path, *args, **kw)
            if path.endswith("/artifacts"):
                result["artifacts"][0]["workflow_run"]["id"] = 555
            return result

        with patch.object(self.f.github, "request", foreign):
            with self.assertRaises(web.HTTPConflict):
                await self.gh("Download", request=g["request"], offset=0)


class Provider(unittest.IsolatedAsyncioTestCase):
    async def test_http_status_and_no_secrets(self):
        from unittest.mock import MagicMock

        gh = Installation()
        gh.tokens = {"read": "fixture-sensitive"}
        for code in [401, 403, 404, 409, 422, 429, 500, 502, 503]:
            c = MagicMock()
            c.request.return_value.__aenter__.return_value.status = code
            with self.assertRaises(web.HTTPException) as exc:
                await gh.request(c, "/installation/repositories")
            self.assertNotIn("fixture-sensitive", str(exc.exception))
            self.assertFalse(c.request.call_args.kwargs["allow_redirects"])
        for body in (b"", b"[]", b"null", b"{"):
            c = MagicMock()
            r = c.request.return_value.__aenter__.return_value
            r.status = 200

            async def chunks(n):
                yield body

            r.content.iter_chunked = chunks
            with self.assertRaises(web.HTTPException):
                await gh.request(c, "/installation/repositories")

    async def test_no_download_auth_or_redirect_chain(self):
        from unittest.mock import MagicMock

        gh = Installation()
        gh.tokens = {"read": "fixture-sensitive"}
        for url in (
            "https://foo.blob.core.windows.net/x",
            "https://bad.invalid/x",
            "https://foo.blob.core.windows.net@bad.invalid/x",
            "http://foo.blob.core.windows.net/x",
        ):
            c = MagicMock()
            r = c.request.return_value.__aenter__.return_value
            r.status = 302
            r.headers = {"Location": url}
            c.get.return_value.__aenter__.return_value.status = 302
            with self.assertRaises(web.HTTPConflict):
                await gh.request(c, "/archive", archive=True)
            if url == "https://foo.blob.core.windows.net/x":
                c.get.assert_called_once_with(url, allow_redirects=False)
            else:
                c.get.assert_not_called()

    def test_invalid_archive_or_source(self):
        from backend.github_result import verify

        for data in [b"not a zip", archive("d" * 40)]:
            with self.assertRaises(web.HTTPConflict):
                verify(data, "a" * 40, "sha256:" + hashlib.sha256(data).hexdigest())
        with self.assertRaises(web.HTTPConflict):
            verify(archive("a" * 40), "a" * 40, "sha256:" + "0" * 64)


class ResultBinding(unittest.IsolatedAsyncioTestCase):
    async def test_inconsistent_job(self):
        from backend.github_result import track

        gh = FakeGitHub("a" * 40)
        run = await gh.request(None, "/runs/42")
        for field, value in (("head_branch", "other"), ("run_attempt", 2),
                             ("status", "in_progress"), ("id", 0), ("run_id", 42.0)):
            with self.subTest(field=field):
                jobs = await gh.request(None, "/jobs")
                jobs["jobs"][0][field] = value
                item = dict(run=42, branch="main", sha=gh.head, auto=True,
                            repoId="22", repo="lab/fixture")
                with patch.object(gh, "request", AsyncMock(side_effect=[run, jobs])):
                    with self.assertRaises(web.HTTPConflict):
                        await track(gh, None, item)

    def test_empty_runner_with_valid_hashes(self):
        from backend.github_result import verify

        sha = "a" * 40
        raw = archive(sha, runner=b"")
        with self.assertRaises(web.HTTPConflict):
            verify(raw, sha, "sha256:" + hashlib.sha256(raw).hexdigest())

    async def test_job_endpoint_pinned_even_without_attempt_field(self):
        from backend.github_result import track

        gh = FakeGitHub("a" * 40)
        run = await gh.request(None, "/runs/42")
        jobs = await gh.request(None, "/jobs")
        del jobs["jobs"][0]["run_attempt"]
        item = dict(run=42, branch="main", sha=gh.head, auto=True,
                    repoId="22", repo="lab/fixture")
        with patch.object(gh, "request", AsyncMock(side_effect=[run, jobs])) as request:
            await track(gh, None, item)
            self.assertEqual(request.await_args.args[1], gh.base + "/actions/runs/42/attempts/1/jobs")
        self.assertEqual(item["state"], "success")

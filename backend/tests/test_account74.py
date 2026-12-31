import base64
import os
import time
import unittest
from unittest.mock import patch, AsyncMock
from aiohttp import web
from backend.github_account import Session
from backend.github_workspace import blob
from backend.github_installation import Installation
from backend.tests import test_agent_tasks as suite
from backend.factory import Factory


class Cloud:
    def __init__(self):
        self.sha = "a" * 40
        self.user = 5
        self.files = {"limit.py": "def eligible(x):\n    return x > 18\n", "two.py": "x = 1\n"}
        self.repo = dict(id=22, full_name="lab/fixture", owner=dict(id=17), permissions=dict(push=True))
        self.installed = True
        self.calls = []
        self.revoked = False

    async def oauth(self, client, path, data, auth=None):
        if auth:
            self.revoked = True
            return {}
        if path.endswith("code"):
            return dict(
                device_code="local-only",
                user_code="TEST-ABCD",
                interval=1,
                expires_in=900,
                verification_uri="https://github.com/login/device",
            )
        return dict(token_type="bearer", access_token="server-only", expires_in=3600)

    async def get(self, client, path):
        if path == "/user":
            return dict(id=self.user, login="tester")
        if path.startswith("/user/installations?"):
            return dict(installations=[dict(id=8, account=dict(login="lab"))])
        if path.startswith("/user/installations/8/repositories?"):
            return dict(repositories=[self.repo] if self.installed else [])
        if path == "/repos/lab/fixture":
            return self.repo
        if "/branches?" in path:
            return [dict(name="main", commit=dict(sha=self.sha))]
        if path.endswith("/branches/main"):
            return dict(name="main", commit=dict(sha=self.sha))
        if "/git/commits/" in path:
            return dict(sha=self.sha, tree=dict(sha="c" * 40))
        if "/git/trees/" in path:
            return dict(
                sha="c" * 40,
                truncated=False,
                tree=[
                    dict(path=k, type="blob", mode="100644", sha=blob(v.encode()), size=len(v.encode()))
                    for k, v in self.files.items()
                ],
            )
        for text in self.files.values():
            if path.endswith("/git/blobs/" + blob(text.encode())):
                return dict(encoding="base64", content=base64.b64encode(text.encode()).decode())
        raise AssertionError(path)

    async def request(self, client, path, role="read", method="GET", body=None, archive=False):
        if path.endswith("/branches/main"):
            return await self.get(client, path)
        assert path == "/graphql" and method == "POST"
        self.calls.append(body["variables"]["input"])
        return dict(data=dict(createCommitOnBranch=dict(commit=dict(oid="d" * 40))))


class Account(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        await suite.Tasks.asyncSetUp(self)
        self.enterContext(
            patch.dict(os.environ, COLAB_GITHUB_CLIENT_ID="fixture", COLAB_GITHUB_CLIENT_SECRET="fixture")
        )
        self.f = Factory(self.a)
        self.cloud = Cloud()
        self.enterContext(patch("backend.github_account.exchange", self.cloud.oauth))
        self.enterContext(patch.object(Session, "get", self.cloud.get))
        self.enterContext(patch.object(Installation, "request", self.cloud.request))
        self.meta = dict(project="A", epoch=self.a.jobs.pool.epoch)
        self.first = await self.f.handle(dict(**self.meta, op="githubDevice"), None)
        self.handle = self.first["handle"]
        self.key = ""
        self.s = self.f.accounts.sessions[self.handle]
        self.s.next = 0
        self.user = await self.call("poll")

    async def call(self, verb, **kw):
        return await self.f.handle(
            dict(self.meta, op="githubAccount", handle=self.handle, workspace=self.key, verb=verb) | kw, None
        )

    async def select(self):
        await self.call("installations")
        rows = await self.call("repos", installation=8)
        self.assertEqual(rows["rows"][0]["name"], "lab/fixture")
        target = dict(repo="lab/fixture", repoId=22, installation=8, repoPage=1)
        await self.call("branches", **target)
        r = await self.call("select", branch="main", sha=self.cloud.sha, **target)
        self.key = r["workspace"]
        return r

    async def stage(self, path, text):
        f = await self.call("open", path=path)
        return await self.call("stage", path=path, version=f["version"], source=text)

    async def test_revoke_and_session_isolation(self):
        self.assertNotIn("local-only", str(self.first))
        self.assertNotIn("server-only", str(self.user))
        with self.assertRaises(web.HTTPGone):
            await self.call("poll", handle="other")
        await self.call("disconnect")
        self.assertTrue(self.cloud.revoked)
        with self.assertRaises(web.HTTPGone):
            await self.call("poll")

    async def test_other_installation_forbidden(self):
        self.cloud.installed = False
        with self.assertRaises(web.HTTPForbidden):
            await self.call(
                "select",
                branch="main",
                sha=self.cloud.sha,
                repo="lab/fixture",
                repoId=22,
                installation=8,
                repoPage=1,
            )

    async def test_switch_identity(self):
        await self.select()
        self.cloud.user = 6
        with self.assertRaises(web.HTTPForbidden):
            await self.call("open", path="limit.py")

    async def test_create_delete_and_resolve(self):
        await self.select()
        await self.stage("two.py", None)
        await self.stage("new.py", "x = 5\n")
        await self.stage("limit.py", "x = 10\n")
        self.cloud.files["limit.py"] = "x = 8\n"
        self.cloud.sha = "b" * 40
        r = await self.call("refresh")
        self.key = r["workspace"]
        self.assertEqual(r["conflicts"], ["limit.py"])
        with self.assertRaises(web.HTTPConflict):
            await self.call("preview")
        f = await self.call("open", path="limit.py")
        self.assertEqual(f["remote"], "x = 8\n")
        self.assertEqual(f["source"], "x = 10\n")
        with self.assertRaises(web.HTTPConflict):
            await self.stage("limit.py", "x = 11\n")
        await self.call("stage", path="limit.py", version=f["version"], resolve=True, source="x = 11\n")
        p = await self.call("preview")
        g = {k: p[k] for k in ("request", "push", "build")}
        for _ in range(2):
            self.assertEqual((await self.call("send", **g))["state"], "committed")
        self.assertEqual(len(self.cloud.calls), 1)
        files = self.cloud.calls[0]["fileChanges"]
        self.assertEqual(files["deletions"], [dict(path="two.py")])
        self.assertEqual([a["path"] for a in files["additions"]], ["limit.py", "new.py"])

    async def test_stale_edit(self):
        await self.select()
        f = await self.call("open", path="limit.py")
        await self.stage("limit.py", "new")
        with self.assertRaises(web.HTTPConflict):
            await self.call("stage", path="limit.py", source="stale", version=f["version"])
        with self.assertRaises(web.HTTPConflict):
            await self.call("open", path="../a.py")

    async def test_ref_move_invalidates_grants_even_on_return(self):
        await self.select()
        await self.stage("two.py", "x = 3\n")
        p = await self.call("preview")
        self.cloud.sha = "b" * 40
        with self.assertRaises(web.HTTPConflict):
            await self.call("preview")
        self.cloud.sha = "a" * 40
        with self.assertRaises(web.HTTPForbidden):
            await self.call("send", **{k: p[k] for k in ("request", "push", "build")})

    async def test_logic_reject_already_good_ambiguous_or_unsafe(self):
        for expr in ("x >= 18", "__import__('sys')", "x**99999", "x"):
            with self.assertRaises(web.HTTPUnprocessableEntity):
                await self.f.handle(
                    dict(
                        **self.meta,
                        op="githubLogic",
                        source="def f(x):\n return " + expr,
                        examples=[[17, False], [18, True], [19, True]]
                    ),
                    None,
                )

    async def test_local_changes_invalidate_grant(self):
        await self.select()
        await self.stage("two.py", "x = 3\n")
        p = await self.call("preview")
        await self.call("discard", path="two.py")
        with self.assertRaises(web.HTTPForbidden):
            await self.call("send", **{k: p[k] for k in ("request", "push", "build")})
        self.assertFalse(self.cloud.calls)

    async def test_poll_throttle_and_denial(self):
        first = await self.f.handle(dict(**self.meta, op="githubDevice"), None)
        self.handle = first["handle"]
        s = self.f.accounts.sessions[self.handle]
        with patch(
            "backend.github_account.exchange",
            AsyncMock(side_effect=[{"error": "slow_down"}, {"error": "access_denied"}]),
        ) as exchange:
            self.assertIn("wait", await self.call("poll"))
            exchange.assert_not_awaited()
            s.next = 0
            self.assertGreater((await self.call("poll"))["wait"], 5)
            s.next = 0
            with self.assertRaises(web.HTTPForbidden):
                await self.call("poll")
            with self.assertRaises(web.HTTPGone):
                await self.call("poll")

    async def test_reject_parent_file_and_case_collision(self):
        await self.select()
        for path in ("limit.py/child.py", "LIMIT.py"):
            with self.assertRaises(web.HTTPConflict):
                await self.stage(path, "x = 10")

    async def test_lost_session_removes_credential(self):
        await self.select()
        session = self.s
        await self.call("disconnect")
        self.assertIsNone(session.access)
        self.assertIsNone(session.device)
        self.assertIsNone(session.workspace)

    async def test_revoke_can_retry_but_not_read(self):
        with patch("backend.github_account.exchange", AsyncMock(side_effect=web.HTTPBadGateway())):
            with self.assertRaises(web.HTTPBadGateway):
                await self.call("disconnect")
        with self.assertRaises(web.HTTPException):
            await self.call("installations")
        await self.call("disconnect")
        self.assertTrue(self.cloud.revoked)

    async def test_disconnect_before_poll(self):
        first = await self.f.handle(dict(**self.meta, op="githubDevice"), None)
        self.handle = first["handle"]
        await self.call("disconnect")
        self.assertFalse(self.cloud.revoked)
        with self.assertRaises(web.HTTPGone):
            await self.call("poll")

    async def test_unlinked_workspace_on_removed_permission(self):
        await self.select()
        await self.stage("two.py", "x=2")
        g = await self.call("preview")
        self.cloud.installed = False
        with self.assertRaises(web.HTTPForbidden):
            await self.call("open", path="limit.py")
        self.cloud.installed = True
        with self.assertRaises(web.HTTPForbidden):
            await self.call("send", **{k: g[k] for k in ("request", "push", "build")})
        self.assertEqual(self.cloud.calls, [])

    async def test_dart_boundary_repair(self):
        for code in ["bool accepts(int n) => n > 18;", "bool accepts(int n) { return n > 18; }"]:
            r = await self.f.handle(
                dict(
                    **self.meta, op="githubLogic", source=code, examples=[[17, False], [18, True], [19, True]]
                ),
                None,
            )
            self.assertEqual(r["source"], code.replace("> 18", ">= 18"))
            self.assertEqual(r["after"], 0)

    async def test_reject_inconsistent_examples(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            await self.f.handle(
                dict(
                    **self.meta,
                    op="githubLogic",
                    source="def f(x):\n return x < 100",
                    examples=[[1, True], [1, False], [2, True]]
                ),
                None,
            )

    async def test_sent_request_after_reselect_new_head(self):
        await self.select()
        await self.stage("two.py", "x = 42")
        p = await self.call("preview")
        g = {k: p[k] for k in ("request", "push", "build")}
        result = await self.call("send", **g)
        self.cloud.sha = result["sha"]
        self.cloud.files["two.py"] = "x = 42"
        r = await self.select()
        self.assertIn(g["request"], r["requests"])
        restored = await self.call("status", request=g["request"])
        self.assertEqual(restored["sha"], self.cloud.sha)
        self.assertEqual(len(self.cloud.calls), 1)

    async def test_dispatch_guard_rejects_untrusted_workflow(self):
        self.cloud.files[".github/workflows/other.yml"] = "on: push"
        await self.select()
        await self.stage("two.py", "x=3")
        with self.assertRaises(web.HTTPConflict):
            await self.call("preview")
        self.assertFalse(self.cloud.calls)

    async def test_no_delete_empty_path_or_duplicate_changed_files(self):
        await self.select()
        with self.assertRaises(web.HTTPException):
            await self.stage("untracked.py", None)
        await self.stage("two.py", "x = 1\n")
        with self.assertRaises(web.HTTPConflict):
            await self.call("preview")

    async def test_no_mutation_after_expiry_or_epoch_rotation(self):
        await self.select()
        await self.stage("two.py", "x=3")
        p = await self.call("preview")
        self.s.expiry = time.monotonic() - 1
        with self.assertRaises(web.HTTPGone):
            await self.call("send", **{k: p[k] for k in ("request", "push", "build")})
        self.assertFalse(self.cloud.calls)
        self.assertIsNone(self.s.access)

    async def test_stale_dispatch_after_selection(self):
        await self.select()
        old = self.key
        await self.stage("two.py", "x=3")
        grant = await self.call("preview")
        await self.select()
        with self.assertRaises(web.HTTPConflict):
            await self.call("send", workspace=old, **{k: grant[k] for k in ("request", "push", "build")})
        self.assertFalse(self.cloud.calls)

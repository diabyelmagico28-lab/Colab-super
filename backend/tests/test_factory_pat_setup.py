import asyncio
import hashlib
import os
import re
import secrets
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

import aiohttp
from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer

from backend.contract import Contract
from backend.factory_build import Transport
from backend.github_account import Session
from backend.server import create_app
from backend.tests.chat_fixture import serve


class FactoryPatSetupTests(unittest.IsolatedAsyncioTestCase):
    async def _start_mock_github(self, *, repo_name="owner/factory-builds", private=False, archived=False, push=True, empty=False, bad_pat=False):
        app = web.Application()
        head_sha = "a" * 40
        tree_sha = "b" * 40

        def _authed(req):
            return not bad_pat and req.headers.get("Authorization") == "Bearer fixture_pat_placeholder_1234567890"

        async def user(req):
            if not _authed(req):
                return web.json_response({"message": "Bad credentials"}, status=401)
            return web.json_response({"id": 42, "login": "owner"})

        async def repo(req):
            if not _authed(req):
                return web.json_response({"message": "Bad credentials"}, status=401)
            full = f"{req.match_info['owner']}/{req.match_info['repo']}"
            if full.lower() != repo_name.lower():
                return web.json_response({"message": "Not Found"}, status=404)
            return web.json_response({
                "id": 99,
                "full_name": repo_name,
                "owner": {"id": 42, "login": "owner"},
                "private": private,
                "visibility": "private" if private else "public",
                "archived": archived,
                "default_branch": "main",
                "permissions": {"push": push, "pull": True},
            })

        async def branch(req):
            if not _authed(req):
                return web.json_response({"message": "Bad credentials"}, status=401)
            if empty:
                return web.json_response({"message": "Branch not found"}, status=404)
            return web.json_response({"name": req.match_info["branch"], "commit": {"sha": head_sha}})

        async def commit(req):
            return web.json_response({"sha": head_sha, "tree": {"sha": tree_sha}})

        async def tree(req):
            readme = b"# Builds\n"
            blob_sha = hashlib.sha1(b"blob %d\0" % len(readme) + readme).hexdigest()
            return web.json_response({
                "sha": tree_sha,
                "truncated": False,
                "tree": [{"path": "README.md", "mode": "100644", "type": "blob", "size": len(readme), "sha": blob_sha}],
            })

        async def requests_list(req):
            return web.json_response([])

        app.router.add_get("/user", user)
        app.router.add_get("/repos/{owner}/{repo}", repo)
        app.router.add_get("/repos/{owner}/{repo}/branches/{branch}", branch)
        app.router.add_get("/repos/{owner}/{repo}/git/commits/{sha}", commit)
        app.router.add_get("/repos/{owner}/{repo}/git/trees/{sha}", tree)
        app.router.add_get("/repos/{owner}/{repo}/pulls", requests_list)
        app.router.add_get("/repos/{owner}/{repo}/actions/runs", lambda _: web.json_response({"workflow_runs": []}))
        runner, url = await serve(app)
        self.addAsyncCleanup(runner.cleanup)
        return url

    async def test_pat_auto_workspace_and_transport_identity(self):
        url = await self._start_mock_github()
        pat = "fixture_pat_placeholder_1234567890"
        token = secrets.token_urlsafe(36)
        env = {
            "COLAB_AGENT_ACCESS": "write",
            "COLAB_REVIEW_PROJECT": "proj-colab-super",
            "COLAB_REVIEW_ROOT": "",
            "COLAB_REVIEW_BRANCH": "",
            "COLAB_REVIEW_COMMIT": "",
            "COLAB_GITHUB_PAT": pat,
            "COLAB_GITHUB_BUILD_REPO": "owner/factory-builds",
        }
        with patch.dict(os.environ, env, clear=True), patch.object(Session, "api_base", url):
            app = create_app("factory", token, providers={}, probe=AsyncMock(return_value={}), strict=True)
            async with TestClient(TestServer(app)) as api:
                info = await (await api.get("/v1/hello", params={"api": "3", "nonce": secrets.token_hex(16)})).json()
                auth = {"Authorization": Contract("factory", token, info["epoch"]).bearer.decode()}
                res = await api.post("/v1/agent/factory-build", headers=auth, json={
                    "op": "repos", "project": "proj-colab-super", "epoch": info["epoch"]
                })
                self.assertEqual(res.status, 200)
                data = await res.json()
                self.assertTrue(data["patConfigured"])
                self.assertIsNone(data["patError"])
                self.assertEqual(len(data["rows"]), 1)
                self.assertEqual(data["rows"][0]["repo"], "owner/factory-builds")
                self.assertEqual(data["rows"][0]["mode"], "pat")
                self.assertNotIn(pat, str(data))

                # githubPat works without GitHub App client_id/secret
                pat_res = await api.post("/v1/agent/factory", headers=auth, json={
                    "op": "githubPat", "project": "proj-colab-super", "epoch": info["epoch"]
                })
                self.assertEqual(pat_res.status, 200)
                pat_data = await pat_res.json()
                self.assertTrue(pat_data["connected"])
                self.assertEqual(pat_data["mode"], "pat")
                self.assertEqual(pat_data["login"], "owner")
                self.assertEqual(pat_data["workspace"]["repo"], "owner/factory-builds")
                self.assertNotIn(pat, str(pat_data))

                # githubDevice still requires GitHub App client_id/secret (503)
                dev_res = await api.post("/v1/agent/factory", headers=auth, json={
                    "op": "githubDevice", "project": "proj-colab-super", "epoch": info["epoch"]
                })
                self.assertEqual(dev_res.status, 503)

                # Disconnect on PAT session works without OAuth credentials
                disc_res = await api.post("/v1/agent/factory", headers=auth, json={
                    "op": "githubAccount", "handle": pat_data["handle"], "verb": "disconnect",
                    "project": "proj-colab-super", "epoch": info["epoch"]
                })
                self.assertEqual(disc_res.status, 200)
                self.assertTrue((await disc_res.json())["disconnected"])

    async def test_pat_transport_identity_live_check(self):
        url = await self._start_mock_github()
        pat = "fixture_pat_placeholder_1234567890"
        from backend.github_account import Accounts
        from backend.pool import Pool
        from types import SimpleNamespace
        agent = SimpleNamespace(
            db=None, mode="write",
            review=SimpleNamespace(project="proj-colab-super"),
            jobs=SimpleNamespace(pool=Pool("host")),
        )
        # Need minimal sqlite table for Delivery.link
        import sqlite3
        agent.db = sqlite3.connect(":memory:")
        self.addCleanup(agent.db.close)
        env = {
            "COLAB_GITHUB_PAT": pat,
            "COLAB_GITHUB_BUILD_REPO": "owner/factory-builds",
        }
        with patch.dict(os.environ, env, clear=True), patch.object(Session, "api_base", url):
            accounts = Accounts(agent)
            async with aiohttp.ClientSession() as client:
                handle, err = await accounts.ensure_pat_workspace(client)
                self.assertIsNone(err)
                self.assertIsNotNone(handle)
                session = accounts.sessions[handle]
                ident = await Transport(session).identity(client)
                self.assertEqual(ident["repo"], "owner/factory-builds")
                self.assertTrue(ident["public"])

    async def test_pat_error_codes(self):
        pat = "fixture_pat_placeholder_1234567890"
        cases = [
            ("missing_repo", {}, "", "build_repo_not_set"),
            ("primary_repo", {}, "diabyelmagico28-lab/Colab-super", "build_repo_must_be_separate"),
            ("private_repo", {"private": True}, "owner/factory-builds", "build_repo_not_public_writable"),
            ("empty_repo", {"empty": True}, "owner/factory-builds", "build_repo_empty_init_readme"),
            ("invalid_pat", {"bad_pat": True}, "owner/factory-builds", "pat_invalid_or_insufficient_scope"),
        ]
        for label, gh_kw, build_repo, expected in cases:
            with self.subTest(case=label):
                url = await self._start_mock_github(**gh_kw)
                token = secrets.token_urlsafe(36)
                env = {
                    "COLAB_AGENT_ACCESS": "write",
                    "COLAB_REVIEW_PROJECT": "proj-colab-super",
                    "COLAB_REVIEW_ROOT": "",
                    "COLAB_REVIEW_BRANCH": "",
                    "COLAB_REVIEW_COMMIT": "",
                    "COLAB_GITHUB_PAT": pat,
                    "COLAB_GITHUB_BUILD_REPO": build_repo,
                }
                with patch.dict(os.environ, env, clear=True), patch.object(Session, "api_base", url):
                    app = create_app("factory", token, providers={}, probe=AsyncMock(return_value={}), strict=True)
                    async with TestClient(TestServer(app)) as api:
                        info = await (await api.get("/v1/hello", params={"api": "3", "nonce": secrets.token_hex(16)})).json()
                        auth = {"Authorization": Contract("factory", token, info["epoch"]).bearer.decode()}
                        data = await (await api.post("/v1/agent/factory-build", headers=auth, json={
                            "op": "repos", "project": "proj-colab-super", "epoch": info["epoch"]
                        })).json()
                        self.assertEqual(data["rows"], [])
                        self.assertEqual(data["patError"], expected)
                        self.assertNotIn(pat, str(data))

    def test_notebook_factory_env_auto_init_and_secrets(self):
        src = Path("tools/notebooks/run.py.txt").read_text()
        self.assertIn("def _factory_env(", src)
        self.assertIn("def _opt_secret(", src)
        ns = {
            "os": os,
            "re": re,
            "shutil": shutil,
            "subprocess": __import__("subprocess"),
            "Path": Path,
            "PLATFORM": "Colab",
            "_get_secret": lambda k: {"GITHUB_PAT": "fixture_pat_fallback_1234567890", "COLAB_GITHUB_BUILD_REPO": "owner/builds"}.get(k, ""),
        }
        # Extract _opt_secret and _factory_env
        start = src.index("def _opt_secret(")
        end = src.index("async def launch()")
        exec(compile(src[start:end], "run.py.txt", "exec"), ns)
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            with patch.dict(os.environ, {}, clear=True):
                env = ns["_factory_env"](root)
                self.assertEqual(env["COLAB_AGENT_ACCESS"], "write")
                self.assertEqual(env["COLAB_REVIEW_PROJECT"], "proj-colab-super")
                self.assertTrue(Path(env["COLAB_REVIEW_ROOT"]).is_dir())
                self.assertTrue((Path(env["COLAB_REVIEW_ROOT"]) / ".git").is_dir())
                self.assertRegex(env["COLAB_REVIEW_COMMIT"], r"^[0-9a-f]{40}$")
                self.assertEqual(env["COLAB_GITHUB_PAT"], "fixture_pat_fallback_1234567890")
                self.assertEqual(env["COLAB_GITHUB_BUILD_REPO"], "owner/builds")

            with patch.dict(os.environ, {"COLAB_AGENT_ACCESS": "off"}, clear=True):
                env_off = ns["_factory_env"](root)
                self.assertEqual(env_off["COLAB_AGENT_ACCESS"], "off")
                self.assertNotIn("COLAB_REVIEW_ROOT", env_off)

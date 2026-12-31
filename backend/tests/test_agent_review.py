import asyncio
import os
import subprocess
import tempfile
from pathlib import Path
from unittest.mock import AsyncMock, patch

from aiohttp.test_utils import AioHTTPTestCase
from backend.server import create_app


class ReviewAPI(AioHTTPTestCase):
    async def get_application(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = root = Path(temp.name).resolve()
        self.git("init", "-q", "-b", "main")
        for path in ["lib/chat.dart", "checks/chat_test.dart", ".hidden/key.py",
                     "credentials.py", "secret.md", "node_modules/client.js", "notes.env"]:
            f = root/path
            f.parent.mkdir(exist_ok=True)
            f.write_text("PRIVATE_FIXTURE_TEXT")
        (root/"outside.py").symlink_to(root/"secret.md")
        self.git("add", ".")
        self.git("commit", "-qm", "sample")
        self.sha = self.git("rev-parse", "HEAD")
        (root/"untracked.py").touch()
        with patch.dict(os.environ, COLAB_REVIEW_PROJECT="workspace", COLAB_REVIEW_ROOT=str(root),
                        COLAB_REVIEW_BRANCH="main", COLAB_REVIEW_COMMIT=self.sha):
            return create_app("lab", "r"*32, providers={}, probe=AsyncMock(return_value={}))

    def git(self, *args):
        return subprocess.check_output(["git", "-c", "user.name=Fixture", "-c",
            "user.email=fixture@example.invalid", *args], cwd=self.root, text=True).strip()

    async def call(self, **fields):
        auth = {"Authorization": "Bearer "+"r"*32}
        info = await (await self.client.get("/v1/sessions", headers=auth)).json()
        data = dict(epoch=info["epoch"], mode="review", action="index", project="workspace", query="")
        data.update(fields)
        return await self.client.post("/v1/agent/review", headers=auth, json=data)

    async def test_index_and_retry_are_scoped_and_read_only(self):
        before = self.git("status", "--porcelain")
        first = await self.call()
        self.assertEqual(first.status, 200)
        result = await first.json()
        self.assertEqual(result["sources"], ["lib/chat.dart"])
        self.assertEqual(result["tests"], ["checks/chat_test.dart"])
        self.assertEqual(result["total"], 2)
        self.assertEqual(result["commit"], self.sha)
        self.assertNotIn("PRIVATE_FIXTURE_TEXT", await first.text())
        self.assertEqual(result, await (await self.call()).json())
        self.assertEqual((await (await self.call(query="unknown")).json())["matches"], 0)
        self.assertEqual(before, self.git("status", "--porcelain"))

    async def test_permissions_and_bad_arguments(self):
        self.assertEqual((await self.client.post("/v1/agent/review", json={})).status, 401)
        for extra in [dict(mode="execute"), dict(project="other"), dict(path="../"),
                      dict(approved=True), dict(branch="other"), dict(command="git status")]+[
                      dict(action=x) for x in ("shell","push","write","deploy","build","mcp","delegate")]:
            with self.subTest(extra=extra):
                self.assertEqual((await self.call(**extra)).status,403)
        for query in ["../outside", None, [], "x"*81]:
            self.assertEqual((await self.call(query=query)).status,400)
        self.assertEqual((await self.call(epoch="stale")).status,409)

    async def test_branch_moved(self):
        self.git("commit","--allow-empty","-qm","new")
        self.assertEqual((await self.call()).status,409)

    async def test_concurrent_timeout_then_recovery(self):
        entered, release = asyncio.Event(), asyncio.Event()

        async def slow(*args):
            entered.set()
            await release.wait()
            raise TimeoutError()

        with patch("backend.agent_review._git", slow):
            first = asyncio.create_task(self.call())
            try:
                await asyncio.wait_for(entered.wait(),2)
                self.assertEqual((await self.call()).status,429)
            finally:
                release.set()
            self.assertEqual((await first).status,504)
        self.assertEqual((await self.call()).status,200)

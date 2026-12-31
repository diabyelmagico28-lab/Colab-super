"""Loopback only. Replace the entire GitHub transport before creating the app."""

import asyncio
import os
import sys
import shutil
from backend.tests.project_cloud import ProjectCloud
import secrets
import subprocess
import tempfile
from pathlib import Path
from unittest.mock import AsyncMock, patch
from aiohttp import web
from backend.server import create_app
from backend.tests.test_account74 import Cloud, Session
from backend.tests.test_release import FakeGitHub, setup, Installation


async def main():
    with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as outputs:
        root = Path(tmp).resolve()

        def git(*args):
            return subprocess.check_output(
                ["git", "-c", "user.name=fixture", "-c", "user.email=f@example.invalid", *args],
                cwd=root,
                text=True,
            ).strip()

        git("init", "-qb", "main")
        (root / "a.py").write_text("old")
        git("add", ".")
        env = setup(root, git)
        fake = FakeGitHub(git("rev-parse", "HEAD"))
        fake.lost = True
        project = "project" in sys.argv
        cloud = ProjectCloud(outputs) if project else Cloud()
        dart = Path(shutil.which("dart")).resolve()
        binary = dart.parent / "cache/dart-sdk/bin/dart"

        async def choose(self, client, path, *args, **kwargs):
            target = cloud if hasattr(self, "session") else fake
            return await target.request(client, path, *args, **kwargs)

        token = secrets.token_urlsafe(32)
        with patch.dict(
            os.environ,
            **env,
            COLAB_AGENT_DART=str(binary if binary.exists() else dart),
            COLAB_GITHUB_CLIENT_ID="fixture",
            COLAB_GITHUB_CLIENT_SECRET="fixture",
            COLAB_REVIEW_ROOT=str(root),
            COLAB_FACTORY_ROOT=str(Path(outputs).resolve()),
            COLAB_REVIEW_PROJECT="A",
            COLAB_REVIEW_BRANCH="main",
            COLAB_REVIEW_COMMIT=fake.head
        ), patch.object(Installation, "request", choose), patch.object(Session, "get", cloud.get), patch(
            "backend.github_account.exchange", cloud.oauth
        ), patch(
            "backend.factory_ci.fetch", cloud.log if project else AsyncMock(side_effect=AssertionError())
        ):
            app = create_app(
                "lab",
                token,
                providers={},
                probe=AsyncMock(return_value={}),
                strict=True,
                database=root / "state.sqlite",
            )
            runner = web.AppRunner(app, access_log=None)
            await runner.setup()
            await web.TCPSite(runner, "127.0.0.1", 0).start()
            print(token, "http://127.0.0.1:" + str(runner.addresses[0][1]), flush=True)
            try:
                await asyncio.Event().wait()
            finally:
                await runner.cleanup()


if __name__ == "__main__":
    asyncio.run(main())

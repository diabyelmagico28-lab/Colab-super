"""Local-only fault fixture: real Git, API, SQLite and Dart parser. No remote requests."""

import asyncio
import os
import shutil
import subprocess
import tempfile
import secrets
from pathlib import Path
from unittest.mock import patch, AsyncMock
from aiohttp import web
from backend.server import create_app


async def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()

        def git(*args):
            return subprocess.check_output(
                ["git", "-c", "user.name=fixture", "-c", "user.email=f@example.invalid", *args],
                cwd=root,
                text=True,
            ).strip()

        git("init", "-qb", "main")
        (root / "view.dart").write_text("void main(){\n  print('test')\n}\n")
        (root / "data.py").write_text("if first\n    pass\nif second\n    pass\n")
        (root / "third.py").write_text("if third\n    pass\n")
        git("add", ".")
        git("commit", "-qm", "fixture")
        dart = Path(shutil.which("dart")).resolve()
        cli = dart.parent / "cache/dart-sdk/bin/dart"
        log = 'view.dart:2:16: Error: test\nFile "data.py", line 1\nFile "third.py", line 1'
        token = secrets.token_urlsafe(32)
        with patch.dict(
            os.environ,
            COLAB_REVIEW_ROOT=str(root),
            COLAB_REVIEW_PROJECT="test",
            COLAB_REVIEW_BRANCH="main",
            COLAB_REVIEW_COMMIT=git("rev-parse", "HEAD"),
            COLAB_AGENT_ACCESS="write",
            COLAB_AGENT_DART=str(cli if cli.exists() else dart),
            COLAB_GITHUB_REPO="lab/fixture",
        ), patch("backend.factory.fetch", AsyncMock(return_value=log)):
            app = create_app(
                "lab",
                token,
                providers={},
                probe=AsyncMock(return_value={}),
                strict=True,
                database=root / "state.sqlite",
            )
            lost = True

            @web.middleware
            async def fault(request, handler):
                nonlocal lost
                response = await handler(request)
                if lost and request.path == "/v1/agent/factory" and response.status == 200:
                    lost = False
                    request.transport.abort()
                return response

            app.middlewares.append(fault)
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

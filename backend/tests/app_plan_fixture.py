"""Local loopback fixture. Real server/auth/database, synthetic model response."""
import asyncio
import json
import os
import secrets
import tempfile
from unittest.mock import AsyncMock, patch
from aiohttp import web
from backend.server import create_app


async def main():
    with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {
        "COLAB_AGENT_ACCESS":"write", "COLAB_REVIEW_PROJECT":"fixture-project",
        "COLAB_REVIEW_ROOT":"", "COLAB_REVIEW_BRANCH":"", "COLAB_REVIEW_COMMIT":"",
    }), patch("backend.app_plans._complete", AsyncMock(return_value=(
        json.dumps(dict(title="Fixture calculator", requirements=["Offline addition"],
                        acceptance=["Enter two plus two => Result shows four"], questions=[])), "local-fixture"
    ))):
        token = secrets.token_urlsafe(32)
        app = create_app("phase9-fixture", token, probe=AsyncMock(return_value={}),
                         providers={}, strict=True, database=tmp+"/state.sqlite")
        first = True
        @web.middleware
        async def drop_once(request, handler):
            nonlocal first
            response = await handler(request)
            if request.path == "/v1/agent/application-plan" and first:
                first = False
                request.transport.abort()
            return response
        app.middlewares.append(drop_once)
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        await web.TCPSite(runner, "127.0.0.1", 0).start()
        # Ephemeral synthetic handshake material goes only to the Dart fixture
        # pipe; it is not part of evidence or standalone execution logs.
        print(token, "http://127.0.0.1:"+str(runner.addresses[0][1]), flush=True)
        try:
            await asyncio.Event().wait()
        finally:
            await runner.cleanup()


if __name__ == "__main__":
    asyncio.run(main())

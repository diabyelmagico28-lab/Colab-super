"""Actual loopback TLS rejection, exposed to Flutter's real chat client."""
import asyncio
import tempfile
from pathlib import Path
from unittest.mock import patch

import aiohttp
from aiohttp import web
from backend.task_notices import TaskPublisher
from backend.tests import chat_fixture
from backend.tests.test_notice_integration import fixture_tls, LoopbackResolver, serve, TOPIC, TOKEN, HOST


async def main():
    with tempfile.TemporaryDirectory() as tmp:
        server_tls, client_tls = await asyncio.to_thread(fixture_tls, Path(tmp))
        sink = web.Application()
        async def reject(request):
            assert await request.text() == "A Colab Super task completed."
            assert request.headers["Authorization"] == "Bearer " + TOKEN
            return web.Response(status=401)
        sink.router.add_post(TOPIC, reject)
        runner, port = await serve(sink, server_tls)
        publisher = TaskPublisher({"COLAB_NTFY_ENABLED":"1", "COLAB_NTFY_URL":f"https://{HOST}{TOPIC}",
                                   "COLAB_NTFY_TOKEN":TOKEN})
        def local_client():
            return aiohttp.ClientSession(connector=aiohttp.TCPConnector(
                resolver=LoopbackResolver(port), ssl=client_tls))
        try:
            with patch("backend.server.TaskPublisher",return_value=publisher), patch("backend.server.ClientSession",side_effect=local_client), patch("backend.server.configured",return_value=None):
                await chat_fixture.main()
        finally:
            await runner.cleanup()


if __name__=="__main__":
    asyncio.run(main())

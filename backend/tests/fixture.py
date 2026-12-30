"""Loopback integration fixture only. Never use simulation in the production server."""
import asyncio
import secrets

from aiohttp import web

from backend.pool import parse_cards
from backend.server import create_app


async def main():
    token = secrets.token_urlsafe(32)
    runners = []
    urls = []
    for host in ("dual", "remote", "duplicate"):
        async def probe(label=host):
            if label == "remote":
                return parse_cards("0, GPU-third, T4, 15360, 15360")
            return parse_cards("0, GPU-first, T4, 15360, 15360\n1, GPU-second, T4, 15360, 15360")

        app = create_app(host, token, probe=probe, providers={})
        if host == "remote":
            # Drop an established channel on the first reservation, before
            # delivery. The following HTTP poll must replay the busy event.
            remote_sockets = []

            async def track(request, response):
                if request.path.endswith('/ws') and response.status == 101:
                    remote_sockets.append(request.transport)

            @web.middleware
            async def interrupt(request, handler):
                if request.path == "/v1/reserve" and remote_sockets:
                    remote_sockets.pop().abort()
                return await handler(request)

            app.on_response_prepare.append(track)
            app.middlewares.append(interrupt)
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        await web.TCPSite(runner, "127.0.0.1", 0).start()
        runners.append(runner)
        urls.append(f"http://127.0.0.1:{runner.addresses[0][1]}")
    print(token, *urls, flush=True)
    try:
        await asyncio.Event().wait()
    finally:
        for runner in runners:
            await runner.cleanup()


if __name__ == "__main__":
    asyncio.run(main())

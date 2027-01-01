"""Loopback integration fixture only. Never use simulation in the production server."""
import asyncio
import os
from pathlib import Path
import secrets

from aiohttp import web

from backend.pool import parse_cards
from backend.server import create_app


async def main():
    token = os.environ.get("BROWSER_TEST_SECRET") or secrets.token_urlsafe(32)
    runners = []
    urls = []
    for host in ("dual", "remote", "duplicate"):
        async def probe(label=host):
            marker = os.getenv("CARD_TEST")
            if label == "dual" and marker:
                extra = Path(marker).read_text()
                return parse_cards("0, GPU-first, T4, 15360, 15360" +
                                   (f"\n1, GPU-{extra}, T4, 15360, 15360" if extra else ""))
            if label == "remote":
                return parse_cards("0, GPU-third, T4, 15360, 15360")
            return parse_cards("0, GPU-first, T4, 15360, 15360\n1, GPU-second, T4, 15360, 15360")

        app = create_app(host, token, probe=probe, providers={})
        if host == "dual":
            dropped = set()
            marker = os.getenv("AUTH_REVOKE_TEST")

            @web.middleware
            async def simulated_revocation(request, handler):
                # Simulates a provider-side session rejection without changing
                # production middleware or the other host.
                if marker and Path(marker).is_file() and request.path != "/v1/hello":
                    return web.Response(status=401)
                return await handler(request)

            app.middlewares.append(simulated_revocation)

            @web.middleware
            async def lost_reply(request, handler):
                result = await handler(request)
                if request.headers.get("X-Lease") and request.path not in dropped:
                    dropped.add(request.path)
                    request.transport.abort()
                return result

            app.middlewares.append(lost_reply)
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

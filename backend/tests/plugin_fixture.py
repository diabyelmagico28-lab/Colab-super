"""Real local-only HTTP fixture for Flutter extension transport integration."""
import asyncio
import secrets
from aiohttp import web
from backend.server import create_app


async def main():
    async def probe():
        return {0: {"deviceIndex": 0, "uuid": "GPU-fixture", "name": "Fixture",
                    "totalMiB": 15360, "freeMiB": 14000}}
    token = secrets.token_urlsafe(32)
    app = create_app("lab", token, probe=probe, providers={}, strict=True)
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

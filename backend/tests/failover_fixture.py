"""Loopback-only fixture. The test controls which devices discovery reports."""
import asyncio
import secrets
import sys
from pathlib import Path

from aiohttp import web

from backend.pool import parse_cards
from backend.server import create_app


async def main():
    marker = Path(sys.argv[1])

    async def probe():
        cards = parse_cards("0, GPU-a, T4, 15360, 15360\n1, GPU-b, T4, 15360, 15360")
        if marker.exists():
            cards.pop(int(marker.name))
        return cards

    token = secrets.token_urlsafe(32)
    runner = web.AppRunner(create_app("pair", token, probe=probe, providers={}), access_log=None)
    await runner.setup()
    await web.TCPSite(runner, "127.0.0.1", 0).start()
    print(f"http://127.0.0.1:{runner.addresses[0][1]}", token, flush=True)
    try:
        await asyncio.Event().wait()
    finally:
        await runner.cleanup()


if __name__ == "__main__":
    asyncio.run(main())

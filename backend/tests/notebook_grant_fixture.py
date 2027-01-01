"""Real local HTTPS server for one-tap pairing; synthetic GPU only."""
import asyncio
import os
import secrets
import ssl
from aiohttp import web
from backend.server import create_app
from backend.pool import parse_cards


async def main():
    token=secrets.token_urlsafe(36)
    async def probe():return parse_cards('0, GPU-pair-test, T4, 15360, 12000')
    app=create_app('pair-fixture',token,probe=probe,providers={},strict=True)
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(os.environ['PAIR_TEST_CERT'],os.environ['PAIR_TEST_KEY'])
    runner=web.AppRunner(app,access_log=None)
    await runner.setup()
    await web.TCPSite(runner,'127.0.0.1',0,ssl_context=ctx).start()
    # Synthetic fixture credentials exclusively over the private test pipe.
    print(token,'https://127.0.0.1:'+str(runner.addresses[0][1]),flush=True)
    try:await asyncio.Event().wait()
    finally:await runner.cleanup()

if __name__=='__main__':asyncio.run(main())

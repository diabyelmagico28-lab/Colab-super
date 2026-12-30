"""Loopback upstream with controlled stream interruptions. No vendor calls."""
import asyncio
import json
import secrets
import os
from collections import Counter

from aiohttp import web

from backend.providers import Provider
from backend.server import create_app


async def serve(app):
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    await web.TCPSite(runner, "127.0.0.1", 0).start()
    return runner, f"http://127.0.0.1:{runner.addresses[0][1]}"


async def main():
    calls = Counter()
    upstream = web.Application()

    async def show(_):
        return web.json_response({"capabilities": ["completion", "tools"],
                                  "model_info": {"test.context_length": 8192}})

    async def chat(request):
        payload = await request.json()
        msgs = payload["messages"]
        assert msgs[0]["role"] == "system" and "tools" not in payload
        assert "private-agent" not in str(payload)
        prompt = msgs[-1]["content"]
        calls[prompt] += 1
        if prompt == "preserve" and calls[prompt] > 1:
            raise web.HTTPBadGateway()
        response = web.StreamResponse(headers={"Content-Type": "application/x-ndjson"})
        await response.prepare(request)

        async def send(value, done=False):
            await response.write((json.dumps({"message": {"content": value}, "done": done}) + "\n").encode())

        try:
            await send("البداية ")
            if prompt == "stop" and calls[prompt] == 1:
                await asyncio.sleep(6)
            else:
                await asyncio.sleep(0.65)
            if prompt == "partial-fail" and calls[prompt] == 2:
                return response
            await send(f"{prompt} #{calls[prompt]} history={len(msgs)-2}", True)
        except ConnectionError:
            pass
        return response

    upstream.router.add_post("/show", show)
    upstream.router.add_post("/chat", chat)
    fake, origin = await serve(upstream)
    local = Provider("ollama", "", "fixture")
    local.base = origin
    cloud = Provider("gemini", "not-a-key", "test-only")
    cloud.base = origin
    cloud.verified = True

    async def probe():
        return {}

    token = secrets.token_urlsafe(32)
    server = create_app("lab", token, probe=probe, providers={"ollama": local, "gemini": cloud},
                        allow_generation=True)
    drop = set()
    dropped_ack = set()

    @web.middleware
    async def faults(request, handler):
        trace = os.getenv("CHAT_TEST_OFFLINE", "")
        if trace and request.path.startswith("/v1/chat-"):
            with open(trace + ".events", "a") as log:
                log.write("1")
        if (request.path.startswith("/v1/chat-") and request.path.endswith(("/ws", "/events"))
                and os.path.isfile(os.environ.get("CHAT_TEST_OFFLINE", ""))):
            if os.environ["CHAT_TEST_OFFLINE"].endswith("auth"):
                raise web.HTTPUnauthorized()
            raise web.HTTPServiceUnavailable()
        if request.path.endswith("/start"):
            marker = os.environ.get("CHAT_TEST_OFFLINE", "")
            if marker:
                with open(marker + ".starts", "a") as log:
                    log.write("1")
            body = await request.json()
            prompt = body["messages"][-1]["content"]
            key = request.match_info["key"]
            if prompt == "drop":
                drop.add(key)
            response = await handler(request)
            if prompt == "all-acks" or (prompt == "ack" and key not in dropped_ack):
                dropped_ack.add(key)
                request.transport.abort()
            return response
        return await handler(request)

    async def prepare(request, response):
        key = request.match_info.get("key")
        if response.status == 101 and key in drop:
            drop.remove(key)
            asyncio.get_running_loop().call_later(0.25, request.transport.abort)

    server.middlewares.append(faults)
    server.on_response_prepare.append(prepare)
    runner, url = await serve(server)
    print(url, token, flush=True)
    try:
        await asyncio.Event().wait()
    finally:
        await runner.cleanup()
        await fake.cleanup()


if __name__ == "__main__":
    asyncio.run(main())

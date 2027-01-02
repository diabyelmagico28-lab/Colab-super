"""Authenticated, single-worker HTTP and WebSocket API for Colab Super."""
import argparse
import asyncio
import contextlib
import json
import time
import os
import re
import secrets

from aiohttp import ClientSession, web

from .agent_review import ProjectReview
from .agent_tasks import AgentTasks
from .app_plans import ApplicationPlans
from .project_builder import ProjectBuilder
from .project_verifier import ProjectVerifier
from .factory_build import FactoryBuild
from .factory_flow import FactoryFlow
from .factory import Factory
from .browser_agent import decide
from .remote_reader import RemoteReader
from .contract import Contract, API
from .notebook_pairing import NotebookGrants
from .plugin_store import PluginStore
from .plugin_remote import PluginError
from .plugin_bundle import BundleError
from .chat_jobs import ChatJobs
from .task_notices import TaskPublisher
from .hub_api import Manager, configured, inspect_public_repo, search_public
from .pool import Pool, discover
from .providers import Provider, ProviderError


def create_app(host, token, *, probe=discover, providers=None, allow_generation=False, database=":memory:", strict=False, factory_compiler_fix=None):
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", host):
        raise ValueError("Set COLAB_HOST_ID to a stable unique host name")
    if not re.fullmatch(r"[A-Za-z0-9_-]{32,256}", token):
        raise ValueError("Set COLAB_TOKEN to a random URL-safe secret (32+ characters)")
    pool = Pool(host)
    reader = RemoteReader(pool)
    contract = Contract(host,token,pool.epoch)
    notebook_grants = NotebookGrants(token,contract)
    providers = Provider.configured() if providers is None else providers
    engine = configured(pool)
    if engine:
        providers["llama"] = engine.provider
    locks = {name: asyncio.Lock() for name in providers}
    notices = TaskPublisher()
    jobs = ChatJobs(pool, providers, locks, allow_generation, database, notify=notices.enqueue)
    manager = Manager(engine, jobs)
    extensions = PluginStore(host, pool.epoch, database)
    sockets = set()
    # Expiring, bounded per-process challenges. Replays never renew a challenge.
    challenges = {}
    nonces = {}

    def issue(nonce):
        now = time.monotonic()
        while nonces and next(iter(nonces.values()))[0] <= now:
            old = next(iter(nonces))
            _, expired = nonces.pop(old)
            challenges.pop(expired, None)
        if nonce in nonces:
            raise web.HTTPConflict()
        if len(nonces) >= 4096:
            raise web.HTTPTooManyRequests()
        challenge = secrets.token_hex(16)
        nonces[nonce] = now + 30, challenge
        challenges[challenge] = nonce
        return challenge
    client = None

    @web.middleware
    async def authenticate(request, handler):
        supplied = request.headers.get("Authorization", "").encode()
        if request.headers.get("Origin"):
            raise web.HTTPForbidden()
        if request.path == "/v1/hello" and request.method=="GET":
            if request.query.get("api") != str(API):
                raise web.HTTPUpgradeRequired(headers={"Upgrade": f"ColabSuper/{API}"})
            nonce = request.query.get("nonce","")
            if not re.fullmatch("[0-9a-f]{32}",nonce):
                raise web.HTTPBadRequest()
            return reply(**contract.hello(nonce), challenge=issue(nonce))
        if request.path == "/v1/notebook/pair/redeem" and request.method == "POST":
            return await handler(request)
        if not secrets.compare_digest(supplied,contract.bearer):
            if not secrets.compare_digest(supplied, ("Bearer " + token).encode()):
                raise web.HTTPUnauthorized()
            if strict and request.method != "GET":
                raise web.HTTPUpgradeRequired(headers={"Upgrade": f"ColabSuper/{API}"})
        return await handler(request)

    app = web.Application(middlewares=[authenticate], client_max_size=65536)

    async def measure():
        try:
            cards = await probe()
        except (OSError, TimeoutError, ValueError):
            cards = None
        pool.update(cards)

    async def monitor():
        while True:
            await asyncio.sleep(3)
            jobs.prune()
            factory.accounts.prune()
            await measure()
            await manager.monitor()

    async def lifecycle(_):
        nonlocal client
        await measure()
        for name, provider in providers.items():
            pool.publish(name, jobs.describe(provider))
        async with ClientSession() as client:
            notices.start(client)
            task = asyncio.create_task(monitor())
            try:
                yield
            finally:
                task.cancel()
                with contextlib.suppress(asyncio.CancelledError):
                    await task
                await notices.close()

    async def shutdown(_):
        await factory_flow.close()
        await factory_build.close()
        factory.accounts.prune(close=True)
        await reader.close()
        await verifier.close()
        await builder.close()
        await plans.close()
        await agent.close()
        await jobs.close()
        await manager.close()
        extensions.close()
        for socket in tuple(sockets):
            await socket.close(code=1001)

    app.cleanup_ctx.append(lifecycle)
    app.on_shutdown.append(shutdown)

    def reply(**data):
        return web.json_response(data, headers={"Cache-Control": "no-store"})

    async def notebook_issue(request):
        # Even compatibility mode cannot issue a grant with a raw legacy bearer.
        if not secrets.compare_digest(request.headers.get("Authorization", "").encode(),contract.bearer):
            raise web.HTTPForbidden()
        try:
            data=await request.json()
        except (ValueError,TypeError):
            raise web.HTTPBadRequest() from None
        return reply(**notebook_grants.issue(data))

    async def notebook_redeem(request):
        try:
            data=await request.json()
        except (ValueError,TypeError):
            raise web.HTTPBadRequest() from None
        return reply(**notebook_grants.redeem(data))

    app.router.add_post("/v1/notebook/pair/issue", notebook_issue)
    app.router.add_post("/v1/notebook/pair/redeem", notebook_redeem)

    async def inventory(request):
        # Keep offline channels for existing observers, not new inventory proofs.
        live = {f"gpu-{i}" for i in pool.cards}
        channels = {k: v.events[-1] for k, v in pool.channels.items()
                    if not k.startswith("gpu-") or k in live}
        proof = {}
        challenge = request.query.get("challenge")
        if challenge is not None:
            if not re.fullmatch("[0-9a-f]{32}", challenge):
                raise web.HTTPBadRequest()
            # Consume before any possible await, even for concurrent GETs.
            nonce = challenges.pop(challenge, None)
            if nonce is None or nonces[nonce][0] <= time.monotonic():
                raise web.HTTPConflict()
            cards = sorted((e["state"]["uuid"], e["state"]["deviceIndex"])
                           for k, e in channels.items() if k.startswith("gpu-"))
            ordered = json.dumps(cards, separators=(",", ":"))
            proof["gpuProof"] = contract.sign(f"inventory|{nonce}|{challenge}|{contract.scope}|{ordered}")
        return reply(**contract.info, probeOk=pool.probe_ok, capabilities=["snapshots","poll","ws","claims"],
                     channels=channels, notices=notices.snapshot(), **proof)

    async def events(request):
        key = request.match_info["key"]
        channel = pool.channels.get(key) or jobs.jobs.get(key)
        if channel is None:
            if jobs.claimed(key):
                raise web.HTTPGone()
            raise web.HTTPNotFound()
        raw = request.query.get("lastEventId", "0")
        if not re.fullmatch(r"[0-9]{1,18}", raw):
            raise web.HTTPBadRequest()
        cursor = int(raw)
        reset = request.query.get("epoch") != pool.epoch
        def snapshot(reset=False):
            packet = dict(epoch=pool.epoch, **channel.read(cursor, reset))
            if key in pool.channels:
                packet["notices"] = notices.snapshot()
                packet["revision"] = pool.inventory_revision
                packet["inventory"] = {f"gpu-{i}": card["uuid"] for i, card in pool.cards.items()}
            return packet

        packet = snapshot(reset)
        if request.path.endswith("/events"):
            return reply(**packet)
        ws = web.WebSocketResponse(heartbeat=10, max_msg_size=4096)
        await ws.prepare(request)
        sockets.add(ws)

        async def drain():
            async for _ in ws:
                await ws.close(code=1008)
            return

        reader = asyncio.create_task(drain())
        try:
            while not ws.closed:
                changed = channel.changed
                if packet["events"]:
                    cursor = packet["events"][-1]["id"]
                try:
                    await ws.send_json(packet)
                except ConnectionError:
                    # A peer can vanish between the state change and the write.
                    # The channel retains its event for lastEventId recovery.
                    break
                with contextlib.suppress(TimeoutError):
                    await asyncio.wait_for(changed.wait(), 3)
                packet = snapshot()
        finally:
            reader.cancel()
            await asyncio.gather(reader, return_exceptions=True)
            sockets.discard(ws)
        return ws

    async def body(request):
        if request.content_type != "application/json":
            raise web.HTTPUnsupportedMediaType()
        try:
            data = await request.json()
            # JSON escapes may decode to unpaired surrogates, even in UTF-8 requests.
            json.dumps(data, ensure_ascii=False, allow_nan=False).encode("utf-8")
        except (LookupError, ValueError, RecursionError):
            raise web.HTTPBadRequest()
        if not isinstance(data, dict):
            raise web.HTTPBadRequest()
        return data

    def lease_key(request, data):
        key = request.headers.get("X-Lease")
        if key is None:
            return None
        if not re.fullmatch("[0-9a-f]{64}", key) or data.get("epoch") != pool.epoch:
            raise web.HTTPConflict()
        return contract.sign("manual|" + pool.epoch + "|" + key)

    async def reserve(request):
        data = await body(request)
        key = lease_key(request, data)
        if key and data.get("check") is True:
            claim = pool.claims.get(key)
            return reply(held=bool(claim and claim[1] > pool.clock()))
        ids = data.get("devices")
        if not isinstance(ids, list) or not ids or len(ids) > 64 or any(
                type(i) is not int or i < 0 for i in ids):
            raise web.HTTPBadRequest()
        try:
            if key in pool.claims:
                raise web.HTTPConflict()
            ticket = pool.acquire(ids, ticket=key)
        except ValueError:
            raise web.HTTPBadRequest()
        except RuntimeError:
            raise web.HTTPConflict()
        if key:
            return reply(held=True, ttlSeconds=60)
        return reply(ticket=ticket, ttlSeconds=60)

    async def release(request):
        data = await body(request)
        ticket = lease_key(request, data) or data.get("ticket")
        if not isinstance(ticket, str) or not ticket:
            raise web.HTTPBadRequest()
        pool.release(ticket)
        return reply(released=True)

    async def cloud(request):
        name = request.match_info["name"]
        provider = providers.get(name)
        if provider is None or name == "llama":
            raise web.HTTPNotFound()
        if locks[name].locked():
            raise web.HTTPConflict()
        async with locks[name]:
            try:
                if request.path.endswith("/verify"):
                    await provider.verify(client)
                    return reply(**provider.state())
                if not allow_generation:
                    raise web.HTTPForbidden()
                prompt = (await body(request)).get("prompt")
                if not isinstance(prompt, str) or not prompt.strip() or len(prompt) > 12000:
                    raise web.HTTPBadRequest()
                return reply(text=await provider.generate(client, prompt))
            except ProviderError:
                return web.json_response({"error": "provider_unavailable"}, status=502)
            finally:
                pool.publish(name, jobs.describe(provider))

    async def models(request):
        if request.method == "POST":
            payload=await body(request)
            if payload.get("action")=="inspect" and payload.get("epoch")==pool.epoch:
                await manager.refresh_ollama(client, force=False)
                return reply(**manager.status(manager.selected(payload)))
            if payload.get('action')=='search' and payload.get('epoch')==pool.epoch:
                return reply(results=await search_public(
                    client,
                    payload.get('query'),
                    source=payload.get('source') or 'huggingface',
                    preset=payload.get('preset'),
                ))
            if payload.get("action") == "model_preflight" and payload.get("epoch") == pool.epoch:
                try:
                    async with asyncio.timeout(30):
                        return reply(**await manager.preflight(payload, client))
                except TimeoutError:
                    raise web.HTTPServiceUnavailable(text="model_source_unreachable")
            if payload.get('action')=='hf_inspect' and payload.get('epoch')==pool.epoch:
                return reply(**await inspect_public_repo(
                    client,
                    payload.get('repo'),
                    source=payload.get('source') or 'huggingface',
                    pool=pool,
                    allowed=manager.selected(payload),
                ))
            await manager.request(payload,client)
        await manager.refresh_ollama(client, force=False)
        return reply(**manager.status())

    app.router.add_get("/v1/models",models)
    app.router.add_post("/v1/models",models)

    async def chat(request):
        job = jobs.submit(request.match_info["key"], await body(request), client,
                          stop=request.path.endswith("/stop"))
        return reply(epoch=pool.epoch, **job.read(0, reset=True))

    app.router.add_post("/v1/chat/{key}/start", chat)
    app.router.add_post("/v1/chat/{key}/stop", chat)
    review = ProjectReview()
    agent = AgentTasks(review, jobs, notify=notices.enqueue)
    factory = Factory(agent)
    plans = ApplicationPlans(agent)
    builder = ProjectBuilder(plans)
    verifier = ProjectVerifier(builder)
    factory_build = FactoryBuild(verifier,factory.accounts)
    factory_flow = FactoryFlow(verifier,factory_build,compiler_fix=factory_compiler_fix)

    async def factory_request(request):
        try:
            return reply(**await factory.handle(await body(request), client))
        except TimeoutError:
            raise web.HTTPGatewayTimeout()
        except OSError:
            raise web.HTTPServiceUnavailable()

    app.router.add_post("/v1/agent/factory", factory_request)

    async def extension_request(request):
        # Add-ons require the existing authenticated v3 session, not a legacy token.
        if not secrets.compare_digest(request.headers.get("Authorization", "").encode(), contract.bearer):
            raise web.HTTPForbidden()
        payload = await body(request)
        try:
            return reply(**await extensions.handle(payload))
        except (PluginError, BundleError) as error:
            return reply(error=str(error))
        except (OSError, ValueError, TypeError, RecursionError):
            return reply(error="invalid_or_unavailable_extension_request")

    app.router.add_post("/v1/extensions", extension_request)


    async def agent_task(request):
        try:
            return reply(**await agent.handle(await body(request), client))
        except TimeoutError:
            raise web.HTTPGatewayTimeout()

    app.router.add_post("/v1/agent/task", agent_task)

    async def application_plan(request):
        try:
            return reply(**await plans.handle(await body(request), client))
        except TimeoutError:
            raise web.HTTPGatewayTimeout() from None

    app.router.add_post("/v1/agent/application-plan", application_plan)

    async def project_builder(request):
        try:
            return reply(**await builder.handle(await body(request), client))
        except TimeoutError:
            raise web.HTTPGatewayTimeout() from None

    app.router.add_post("/v1/agent/project-builder", project_builder)

    async def project_verifier(request):
        try:
            return reply(**await verifier.handle(await body(request), client))
        except TimeoutError:
            raise web.HTTPGatewayTimeout() from None

    app.router.add_post("/v1/agent/project-verifier", project_verifier)
    async def factory_build_request(request):
        try:
            return reply(**await factory_build.handle(await body(request), client))
        except TimeoutError:
            raise web.HTTPGatewayTimeout() from None
        except (ValueError,TypeError,KeyError,AttributeError,IndexError):
            raise web.HTTPBadGateway() from None

    app.router.add_post("/v1/agent/factory-build", factory_build_request)

    async def factory_flow_request(request):
        try:
            return reply(**await factory_flow.handle(await body(request), client))
        except TimeoutError:
            raise web.HTTPGatewayTimeout() from None
        except (ValueError,TypeError,KeyError,AttributeError,IndexError):
            raise web.HTTPBadGateway() from None

    app.router.add_post("/v1/agent/factory-flow", factory_flow_request)
    async def browser_step(request):
        return reply(**decide(await body(request), pool.epoch))

    async def remote_article(request):
        return reply(**await reader.call(await body(request)))

    app.router.add_post("/v1/agent/browser", browser_step)
    app.router.add_post("/v1/agent/browser-use", remote_article)

    async def review_project(request):
        return reply(**await review.inspect(await body(request), pool.epoch))

    app.router.add_post("/v1/agent/review", review_project)
    app.router.add_get("/v1/sessions", inventory)
    app.router.add_get("/v1/{key}/events", events)
    app.router.add_get("/v1/{key}/ws", events)
    app.router.add_post("/v1/reserve", reserve)
    app.router.add_post("/v1/release", release)
    app.router.add_post("/v1/providers/{name}/verify", cloud)
    app.router.add_post("/v1/providers/{name}/generate", cloud)
    return app


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description="Colab Super • سيرفر واحد لكل جهاز",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""من جذر المشروع
  python3 -m pip install -r backend/requirements.txt
  export COLAB_HOST_ID=server-a
  export COLAB_TOKEN="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
  python3 -m backend.server

يعمل على 127.0.0.1 والمنفذ PORT أو 8787. استخدم عنوان HTTPS موثوقًا يدعم
WebSocket لربط الهاتف. أدخل رمز الاتصال في جلسات GPU واحفظه في مكان خاص.
استخدم اسمًا ثابتًا ومختلفًا لكل جهاز. لا تشغّل أكثر من نسخة لنفس الكروت.
تُكتشف الكروت عن طريق nvidia-smi. الحجز داخل هذا السيرفر فقط.

إعداد الخدمات اختياري على السيرفر
  OLLAMA_MODEL  (نموذج مثبت محليًا على منفذ 11434)
  GEMINI_API_KEY + GEMINI_MODEL
  OPENROUTER_API_KEY + OPENROUTER_MODEL
استخدم معرّف نموذج صريحًا. التوليد الخارجي مغلق افتراضيًا وقد يستهلك رصيدًا
عند التفعيل الصريح عبر COLAB_ALLOW_GENERATION=1. لا تضع المفاتيح داخل المشروع.""")
    parser.parse_args()
    from pathlib import Path
    state = Path(os.environ.get("COLAB_STATE_DIR", Path.home() / ".colab-super"))
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    server = create_app(os.getenv("COLAB_HOST_ID", ""), os.getenv("COLAB_TOKEN", ""),
                        database=state / "claims.sqlite3", strict=True,
                        allow_generation=os.getenv("COLAB_ALLOW_GENERATION") == "1")
    web.run_app(server, host="127.0.0.1", port=int(os.getenv("PORT", "8787")),
                access_log=None)

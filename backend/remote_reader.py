"""Opt-in public HTML reader for a private Linux coordinator."""
import asyncio
import ipaddress
import json
import os
import re
import signal
import tempfile
import time
from pathlib import Path
from urllib.parse import urljoin, urlsplit

from aiohttp import ClientError, ClientSession, DummyCookieJar, TCPConnector, web
from aiohttp.resolver import ThreadedResolver

from . import advanced_browser, browser_vision
from .log_redaction import redact

LIMIT = 1_048_576
PRIVATE = re.compile("logout|signout|delete|confirm|checkout|billing|login|account|auth|token|admin|session|unsubscribe|reset|payment", re.I)


def allowed(url, domains):
    if not isinstance(url, str) or len(url) > 480 or not re.fullmatch(
        r"https://[a-z0-9.-]+/[A-Za-z0-9/_.-]*", url
    ):
        return False
    u = urlsplit(url)
    return (u.hostname in domains and bool(re.fullmatch(r"[a-z0-9.-]+[.][a-z]{2,}", u.hostname))
            and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                    for label in u.hostname.split("."))
            and not PRIVATE.search(u.path) and not set(u.path.split("/")) & {".", ".."})


class PublicResolver(ThreadedResolver):
    async def resolve(self, *args, **kwargs):
        answers = await super().resolve(*args, **kwargs)
        for row in answers:
            ip = ipaddress.ip_address(row["host"])
            if not ip.is_global or ip.is_multicast or getattr(ip, "ipv4_mapped", None):
                raise web.HTTPForbidden()
        return answers


async def fetch(url):
    async with ClientSession(connector=TCPConnector(resolver=PublicResolver()),
                             cookie_jar=DummyCookieJar(), auto_decompress=False,
                             headers={"Accept-Encoding": "identity"}) as client:
        async with client.get(url, allow_redirects=False) as r:
            if r.status != 200 or r.content_type != "text/html" or r.headers.get("Content-Encoding", "identity") != "identity":
                raise web.HTTPBadGateway()
            data = bytearray()
            async for chunk in r.content.iter_chunked(32768):
                data.extend(chunk)
                if len(data) > LIMIT:
                    raise web.HTTPRequestEntityTooLarge(max_size=LIMIT, actual_size=len(data))
            return bytes(data).decode("utf-8")


async def worker(python, chrome, html, *, interactive=False, ocr=False):
    with tempfile.TemporaryDirectory(prefix="super-reader-") as home:
        env = dict(HOME=home, TMPDIR=home, PATH="/usr/local/bin:/usr/bin:/bin", CHROMIUM_BINARY=chrome,
                   ANONYMIZED_TELEMETRY="false", BROWSER_USE_LOGGING_LEVEL="error", LANG="C.UTF-8")
        if interactive:
            env["SUPER_INTERACTIVE"] = "1"
            env["SUPER_OCR"] = "1" if ocr else "0"
        proc = await asyncio.create_subprocess_exec(
            python, "-I", str(Path(__file__).resolve().with_name("browser_use_worker.py")),
            cwd=home, env=env, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL, start_new_session=True)
        try:
            await proc.communicate(html.encode())
            output = Path(home) / "result.json"
            if proc.returncode or output.stat().st_size > LIMIT:
                raise web.HTTPBadGateway()
            return json.loads(output.read_text(encoding="utf-8"))
        finally:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            await proc.wait()


def article(url, result):
    text = result["excerpt"]
    if not isinstance(text, str) or len(text) > 4000 or not isinstance(result["links"], list):
        raise web.HTTPBadGateway()
    links = {}
    for href, title in result["links"][:100]:
        if not isinstance(href, str) or not isinstance(title, str):
            raise web.HTTPBadGateway()
        try:
            target = urljoin(url, href)
        except ValueError:
            continue
        if target != url and allowed(target, {urlsplit(url).hostname}):
            links.setdefault(target, title[:100])
        if len(links) >= 10:
            break
    return dict(excerpt=text, links=list(map(list, links.items())))


def live_diagnostics(raw):
    """Only bounded counts and fixed machine-readable reasons cross the API."""
    limits = dict(steps=advanced_browser.MAX_STEPS,
                  requests=advanced_browser.MAX_REQUESTS,
                  denied=advanced_browser.MAX_DIAGNOSTIC_COUNT,
                  capped=advanced_browser.MAX_DIAGNOSTIC_COUNT,
                  unavailable=advanced_browser.MAX_DIAGNOSTIC_COUNT,
                  action_failures=advanced_browser.MAX_DIAGNOSTIC_COUNT,
                  frame_failures=advanced_browser.MAX_DIAGNOSTIC_COUNT,
                  frames_omitted=advanced_browser.MAX_DIAGNOSTIC_COUNT,
                  content_truncated=1)
    counts = {}
    missing = False
    for key, limit in limits.items():
        if key not in raw:
            missing = True
            counts[key] = 0
            continue
        value = raw[key]
        if type(value) is not int or not 0 <= value <= limit:
            raise ValueError("Invalid live browser diagnostic")
        counts[key] = value
    # Optional pair retains the previous wire contract for older worker
    # fixtures; the current worker always emits both counters.
    settle_limits = dict(dom_unsettled=advanced_browser.MAX_SETTLE_ROUNDS,
                         dom_samples=advanced_browser.MAX_SETTLE_SAMPLES)
    if any(key in raw for key in settle_limits):
        for key, limit in settle_limits.items():
            value = raw.get(key)
            if type(value) is not int or not 0 <= value <= limit:
                raise ValueError("Invalid DOM settle diagnostic")
            counts[key] = value
    if (counts["capped"] + counts["unavailable"] > counts["denied"]):
        raise ValueError("Inconsistent live browser diagnostic")
    reasons = []
    if counts["denied"]:
        reasons.append("resource_denied")
    if counts["capped"] or counts["requests"] == limits["requests"]:
        reasons.append("resource_budget")
    if counts["unavailable"]:
        reasons.append("resource_unavailable")
    if counts["steps"] == limits["steps"]:
        reasons.append("step_budget")
    for key in ("action_failures", "frame_failures", "frames_omitted", "content_truncated"):
        if counts[key]:
            reasons.append(key)
    if counts.get("dom_unsettled", 0):
        reasons.append("dom_unsettled")
    if missing:
        reasons.append("diagnostics_unavailable")
    return dict(partial=bool(reasons), reasons=reasons, counts=counts)


class RemoteReader:
    def __init__(self, pool):
        self.pool = pool
        self.running = {}
        self.cancelled = {}
        self.vision_budget = browser_vision.VisionBudget()

    async def call(self, d):
        if not isinstance(d, dict) or d.get("epoch") != self.pool.epoch:
            raise web.HTTPConflict()
        step = d.get("step")
        if not isinstance(step, str) or not re.fullmatch("[a-f0-9]{32}", step) or d.get("profile") != "browser-chat":
            raise web.HTTPForbidden()
        base = {"epoch", "step", "profile", "action"}
        now = time.monotonic()
        self.cancelled = {k:v for k,v in self.cancelled.items() if v > now}
        if d.get("action") == "stop" and set(d) == base:
            if len(self.cancelled) >= 256:
                self.cancelled.pop(next(iter(self.cancelled)))
            self.cancelled[step] = now + 75
            if step in self.running:
                self.running[step].cancel()
            return dict(step=step, stopped=True)
        if step in self.cancelled:
            raise web.HTTPConflict()
        interactive = d.get("action") == "interactive"
        live = d.get("action") == "live"
        if live:
            if set(d) != base | {"url", "vision"} or type(d["vision"]) is not bool:
                raise web.HTTPBadRequest()
        elif interactive:
            if set(d) != base | {"url", "ocr"} or type(d["ocr"]) is not bool:
                raise web.HTTPBadRequest()
        elif d.get("action") != "read" or set(d) != base | {"url"}:
            raise web.HTTPBadRequest()
        python = os.getenv("COLAB_BROWSER_USE_LIVE_PYTHON" if live else "COLAB_BROWSER_USE_PYTHON", "")
        chrome = os.getenv("COLAB_BROWSER_USE_CHROME", "")
        domains = set(os.getenv("COLAB_BROWSER_USE_HOSTS", "").split(","))
        if os.name != "posix" or not all(os.path.isabs(p) and os.path.isfile(p) and os.access(p, os.X_OK)
                                         for p in (python, chrome)):
            raise web.HTTPServiceUnavailable(text="BROWSER_ISOLATION_UNAVAILABLE" if live else None)
        url = d["url"]
        if interactive or live:
            domains &= set(os.getenv("COLAB_BROWSER_USE_DYNAMIC_HOSTS", "").split(","))
        if live:
            domains &= set(os.getenv("COLAB_BROWSER_USE_LIVE_HOSTS", "").split(","))
        if not allowed(url, domains):
            raise web.HTTPForbidden()
        if self.running:
            raise web.HTTPTooManyRequests()

        async def read():
            if live:
                settings = browser_vision.config() if d["vision"] else None
                raw = await asyncio.wait_for(advanced_browser.worker(python, chrome, url, bool(settings)), 19 if settings else 26)
                image = raw.pop("image", None)
                if d["epoch"] != self.pool.epoch:
                    raise web.HTTPConflict()
                # Model output is prose only. No tool, selector or URL is derived
                # from it; the existing deterministic mission uses allowed links.
                result = article(url, raw)
                result.update(live_diagnostics(raw))
                result["excerpt"] = redact(result["excerpt"])[:4000]
                result["links"] = [[href, redact(title)[:100]] for href, title in result["links"]]
                result["source_excerpt"] = result["excerpt"]
                if d["vision"] and not settings:
                    notice = "الرؤية الدلالية غير مفعلة أو غير مهيأة."
                elif image and settings:
                    if not self.vision_budget.reserve():
                        notice = "تم بلوغ سقف الرؤية (استدعاءان لكل 75 ثانية)."
                    else:
                        try:
                            description = await browser_vision.describe(image, settings)
                            notice = "وصف بصري غير موثوق — " + redact(description)
                        except ValueError:
                            notice = "تعذّر تحليل الصورة الدلالي."
                elif d["vision"]:
                    notice = "لم تُستخدم الرؤية: النص كافٍ أو لا توجد صورة canvas مؤهلة."
                else:
                    notice = ""
                result["vision_notice"] = notice
                if notice:
                    result["excerpt"] = (notice + "\n" + result["excerpt"])[:4000]
                return result
            html = await fetch(url)
            if d["epoch"] != self.pool.epoch:
                raise web.HTTPConflict()
            options = dict(interactive=True, ocr=d["ocr"]) if interactive else {}
            return article(url, await worker(python, chrome, html, **options))

        task = self.running[step] = asyncio.create_task(read())
        try:
            result = await asyncio.wait_for(task, timeout=27)
            if d["epoch"] != self.pool.epoch:
                raise web.HTTPConflict()
            return dict(step=step, url=url, epoch=d["epoch"], article=result)
        except asyncio.CancelledError:
            raise web.HTTPConflict() from None
        except TimeoutError:
            raise web.HTTPGatewayTimeout() from None
        except advanced_browser.IsolationUnavailable:
            raise web.HTTPServiceUnavailable(text="BROWSER_ISOLATION_UNAVAILABLE") from None
        except (ClientError, OSError, ValueError, KeyError, TypeError):
            raise web.HTTPBadGateway() from None
        finally:
            self.running.pop(step, None)

    async def close(self):
        tasks = list(self.running.values())
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)

"""Opt-in live, read-only browsing; Chromium has NO network namespace egress.

The Python broker alone fetches public same-origin assets using validated DNS.
Page/vision output is data, never a tool instruction. No cookies or auth are
forwarded, no POST, no login, no user-supplied code, no persistent screenshots.
"""
import asyncio
import base64
import ipaddress
import json
import os
import re
import shlex
import signal
import sys
import tempfile
import time
from pathlib import Path
from urllib.parse import urlsplit

from aiohttp import ClientSession, ClientTimeout, ClientError, DummyCookieJar, TCPConnector
from aiohttp.resolver import ThreadedResolver

MAX_RESOURCE = 1_048_576
MAX_TOTAL = 12 * MAX_RESOURCE
MAX_REQUESTS = 64
MAX_STEPS = 8
MAX_SETTLE_ROUNDS = 4
SETTLE_DELAYS = (.10,.16,.24,.36,.48,.48)
MAX_SETTLE_SAMPLES = MAX_SETTLE_ROUNDS * len(SETTLE_DELAYS)
MAX_DIAGNOSTIC_COUNT = 1_000_000
PRIVATE = re.compile(r"logout|signout|delete|confirm|checkout|billing|login|account|auth|token|admin|session|unsubscribe|reset|payment|password|secret|credential|purchase|remove|transfer|submit", re.I)
SAFE_TYPE = re.compile(r"^(?:text/(?:html|plain|css|javascript)|application/(?:json|javascript|x-javascript|wasm|font-woff)|image/(?:png|jpeg|webp|gif|svg\+xml)|font/(?:woff2?|ttf|otf))$")
RESOURCES = {"document","script","stylesheet","xhr","fetch","image","font"}
_RETRY = object()


class OriginPolicy:
    """Exact approved origin. Lab exception is constructor-only (not API/env)."""
    def __init__(self, url, *, lab_origin=None):
        self.lab_origin = lab_origin
        self.origin = self._origin(url)
        if not self.origin or (lab_origin is not None and self.origin != lab_origin):
            raise ValueError("Invalid browsing origin")

    def _origin(self, url):
        try:
            if not isinstance(url, str) or len(url) > 768 or any(ord(c) <= 32 for c in url):
                return None
            u = urlsplit(url)
            if not u.hostname or u.username or u.password or u.fragment:
                return None
            if u.scheme not in ("https", "http"):
                return None
            host = u.hostname
            if not re.fullmatch(r"/[A-Za-z0-9/_.~-]*", u.path or "/") or PRIVATE.search(u.path):
                return None
            if set(u.path.split("/")) & {".", ".."}:
                return None
            # Public GET query is narrowly limited, not a channel for keys or arbitrary code.
            if len(u.query) > 160 or not re.fullmatch(r"[A-Za-z0-9_=&.~-]*", u.query) or PRIVATE.search(u.query):
                return None
            if self.lab_origin is not None:
                origin = f"{u.scheme}://{host}:{u.port}"
                return origin if (u.scheme == "http" and host == "127.0.0.1"
                                  and u.port and u.netloc == f"{host}:{u.port}"
                                  and origin == self.lab_origin) else None
            # Production public HTTPS only; HTTP loopback is NEVER allowed.
            if (u.scheme != "https" or u.port not in (None, 443) or u.netloc != host
                    or not re.fullmatch(r"[a-z0-9.-]+\.[a-z]{2,}", host)
                    or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", p) for p in host.split("."))):
                return None
            return "https://" + host
        except (ValueError, TypeError):
            return None

    def allows(self, url):
        return self._origin(url) == self.origin


class GlobalDNS(ThreadedResolver):
    async def resolve(self, *args, **kwargs):
        records = await super().resolve(*args, **kwargs)
        if not records:
            raise OSError("No public address")
        for row in records:
            ip = ipaddress.ip_address(row["host"])
            if not ip.is_global or ip.is_multicast or getattr(ip, "ipv4_mapped", None):
                raise OSError("Private address refused")
        return records


class Broker:
    def __init__(self, policy):
        self.policy = policy
        self.requests = self.total = 0
        self.denied = self.capped = self.unavailable = 0
        self.client = None

    async def __aenter__(self):
        self.client = ClientSession(
            connector=TCPConnector(resolver=GlobalDNS(), use_dns_cache=False, limit=4),
            cookie_jar=DummyCookieJar(), auto_decompress=False, trust_env=False,
            headers={"Accept-Encoding":"identity", "User-Agent":"ColabSuperPublicReader/1"},
            timeout=ClientTimeout(total=8))
        return self

    async def __aexit__(self, *_):
        await self.client.close()

    async def fetch(self, url, method, resource):
        # At most one retry for an explicit transient public GET response.
        # Never retry denied destinations, auth errors or redirects.
        result = await self._fetch_once(url, method, resource)
        if result is _RETRY:
            await asyncio.sleep(.25)
            result = await self._fetch_once(url, method, resource)
        if result is _RETRY:
            self.denied += 1
            self.unavailable += 1
            return None
        return result

    async def _fetch_once(self, url, method, resource):
        if (method != "GET" or resource not in RESOURCES or
                not self.policy.allows(url)):
            self.denied += 1
            return None
        if self.requests >= MAX_REQUESTS or self.total >= MAX_TOTAL:
            self.denied += 1
            self.capped += 1
            return None
        self.requests += 1
        try:
            async with self.client.get(url, allow_redirects=False) as response:
                if response.status in (502,503,504):
                    return _RETRY
                content_type = response.headers.get("Content-Type", "").split(";",1)[0].lower().strip()
                if (response.status != 200 or response.headers.get("Content-Encoding","identity") != "identity"
                        or not SAFE_TYPE.fullmatch(content_type) or response.headers.get("Content-Disposition")):
                    self.denied += 1
                    self.unavailable += 1
                    return None
                data = bytearray()
                async for chunk in response.content.iter_chunked(32768):
                    self.total += len(chunk)
                    if self.total > MAX_TOTAL or len(data)+len(chunk)>MAX_RESOURCE:
                        self.denied += 1
                        self.capped += 1
                        return None
                    data.extend(chunk)
                headers = {"Content-Type":response.headers.get("Content-Type", content_type),
                           "Cache-Control":"no-store"}
                # Preserve origin CSP, but never forward Set-Cookie or auth headers.
                if "Content-Security-Policy" in response.headers:
                    headers["Content-Security-Policy"] = response.headers["Content-Security-Policy"]
                return dict(status=200,headers=headers,body=bytes(data))
        except (ClientError, OSError, asyncio.TimeoutError, ValueError):
            self.denied += 1
            self.unavailable += 1
            return None


class IsolationUnavailable(RuntimeError):
    """No trusted, working isolated browser on this host."""


def isolated_launcher(home, chrome):
    """Require a real network namespace; never fall back to unsafe Chrome."""
    from shutil import which
    home, chrome = Path(home).resolve(), Path(chrome).resolve()
    if (sys.platform != "linux" or os.geteuid() == 0 or not chrome.is_file()
            or not os.access(chrome, os.X_OK)):
        raise IsolationUnavailable("Non-root Linux with Chrome required")
    if not (chrome.is_relative_to("/usr") or chrome.is_relative_to("/opt")):
        raise IsolationUnavailable("Chromium must be installed in /usr or /opt")
    if __package__:
        from . import browser_pipe
    else:
        # The isolated worker runs with python -I. Never search the caller's cwd.
        import importlib.util
        spec = importlib.util.spec_from_file_location("browser_pipe", Path(__file__).with_name("browser_pipe.py"))
        browser_pipe = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(browser_pipe)
    try:
        service = browser_pipe.configured()
    except OSError as exc:
        raise IsolationUnavailable("Invalid browser service") from exc
    if service:
        if chrome != Path("/opt/google/chrome/chrome"):
            raise IsolationUnavailable("Service browser mismatch")
        launcher = home / "isolated-chromium"
        command = shlex.join([sys.executable, "-I", str(Path(browser_pipe.__file__).resolve())])
        launcher.write_text("#!/bin/sh\nexec " + command + "\n")
        launcher.chmod(0o700)
        return str(launcher)
    bwrap = which("bwrap")
    if not bwrap:
        raise IsolationUnavailable("No isolated launcher installed")
    args = [bwrap,"--die-with-parent","--unshare-net","--unshare-pid","--unshare-ipc",
            "--unshare-uts","--new-session","--proc","/proc","--dev","/dev","--tmpfs","/tmp",
            "--ro-bind","/usr","/usr"]
    for p in ("/bin","/sbin","/lib","/lib64","/etc/fonts","/etc/ssl/certs","/etc/ld.so.cache",
              "/etc/passwd","/etc/group","/etc/chromium.d","/etc/localtime"):
        if Path(p).exists():
            args += ["--ro-bind",p,p]
    if chrome.is_relative_to("/opt"):
        args += ["--ro-bind",str(chrome.parent),str(chrome.parent)]
    args += ["--bind",str(home),str(home),"--chdir",str(home),"--",str(chrome)]
    launcher = home/"isolated-chromium"
    launcher.write_text("#!/bin/sh\nexec " + " ".join(shlex.quote(x) for x in args) + ' "$@"\n')
    launcher.chmod(0o700)
    return str(launcher)


EXTRACT = r"""() => {
 const visible = n => { const r=n.getBoundingClientRect(); return !n.closest('form,script,style,[contenteditable],[hidden],[inert],[aria-hidden="true"],[role="dialog"],dialog') && r.width>0 && r.height>0 && getComputedStyle(n).visibility!=='hidden' && getComputedStyle(n).display!=='none'; };
 const area=document.querySelector('main,article')||document.body;
 if(!area) return {excerpt:'',links:[]};
 const text=n=>(n.innerText||'').replace(/\s+/g,' ').trim();
 const paragraphs=area.querySelectorAll('h1,h2,h3,p,li'), anchors=area.querySelectorAll('a[href]:not([download])');
 const excerpt=Array.from(paragraphs).slice(0,120).filter(visible).map(text).filter(Boolean).join('\n');
 return {excerpt:excerpt.slice(0,3900), truncated:paragraphs.length>120||anchors.length>60||excerpt.length>3900,
 links:Array.from(anchors).slice(0,60).filter(visible).map(n=>[n.getAttribute('href').slice(0,480),text(n).slice(0,100)])};
}"""
# All selectors/actions are fixed by code, including exact labels. Page text
# cannot become a selector, URL, tool call or command.
MORE = re.compile(r"^(show more|read more|expand|mehr anzeigen|weiterlesen|عرض المزيد|اقرأ المزيد)$",re.I)
CLOSE = re.compile(r"^(close|dismiss|schließen|إغلاق|اغلاق|×)$",re.I)


async def settle(page):
    """Return (settled, samples attempted, failed) within six samples."""
    prior, stable = None, 0
    samples = 0
    for delay in SETTLE_DELAYS:
        await asyncio.sleep(delay)
        samples += 1
        try:
            value = await page.evaluate("() => [(document.body?.innerText||'').slice(0,4000),document.body?.scrollHeight||0]")
            if (not isinstance(value, list) or len(value) != 2 or
                    not isinstance(value[0], str) or type(value[1]) is not int):
                return False, samples, True
        except Exception:
            return False, samples, True
        stable = stable+1 if value == prior and value[0] else 0
        if stable >= 2:
            return True, samples, False
        prior = value
    return False, samples, False


async def collect(page, policy, vision):
    """DOM-first bounded task. Same-origin frames; safe disclosure/close only."""
    visited = set()
    steps = action_failures = frame_failures = 0
    frames_omitted = 0
    content_truncated = False
    dom_unsettled = dom_samples = 0

    async def sample_dom():
        nonlocal dom_unsettled, dom_samples, action_failures
        try:
            stable, samples, failed = await settle(page)
        except Exception:
            # Unexpected sampler failure is uncertainty, never a complete result.
            dom_unsettled += 1
            action_failures += 1
            return
        dom_samples += samples
        if not stable:
            dom_unsettled += 1
        if failed:
            action_failures += 1

    def contexts():
        nonlocal frames_omitted
        frames = page.frames
        eligible = [f for f in frames[:5] if policy.allows(f.url)]
        frames_omitted = min(MAX_DIAGNOSTIC_COUNT, max(frames_omitted, len(frames) - len(eligible)))
        return eligible

    for _ in range(MAX_SETTLE_ROUNDS - 1):
        await sample_dom()
        progress = False
        for frame in contexts():
            if steps >= MAX_STEPS:
                break
            for selector, pattern in [
                ('[role="dialog"] button[type="button"],dialog button[type="button"]', CLOSE),
                ('details:not([open]) > summary,button[type="button"][aria-expanded="false"]', MORE)
            ]:
                try:
                    nodes = frame.locator(selector).filter(has_text=pattern)
                    count = await nodes.count()
                    if count > 30:
                        content_truncated = True
                    for n in range(min(count,30)):
                        if steps >= MAX_STEPS:
                            break
                        target = nodes.nth(n)
                        if not await target.is_visible():
                            continue
                        if await target.evaluate("""n=>Boolean(n.closest('form,a,[contenteditable],[download]')||n.form||n.querySelector('a,input,select,textarea,button'))"""):
                            continue
                        label = (await target.inner_text())[:100]
                        state = (frame.url, selector, label, (await frame.locator('body').inner_text(timeout=1000))[:300])
                        if state in visited:
                            continue
                        visited.add(state)
                        if not policy.allows(frame.url):
                            action_failures += 1
                            break
                        steps += 1
                        try:
                            await target.click(timeout=1500, no_wait_after=True)
                        except Exception:
                            action_failures += 1
                            continue
                        progress = True
                        break
                except Exception:
                    action_failures += 1
                if steps >= MAX_STEPS:
                    break
        if steps < MAX_STEPS:
            steps += 1
            try:
                # Fixed scrolling only; no untrusted selectors or coordinates.
                await page.evaluate("() => window.scrollBy(0, Math.max(200, innerHeight*0.8))")
            except Exception:
                action_failures += 1
        if not progress and steps >= 3:
            break
    await sample_dom()
    texts, links = [], []
    image = None
    for frame in contexts():
        try:
            if not policy.allows(frame.url):
                frame_failures += 1
                continue
            result = await frame.evaluate(EXTRACT)
            if (not policy.allows(frame.url) or not isinstance(result, dict)
                    or not isinstance(result.get("excerpt"), str)
                    or not isinstance(result.get("links"), list)):
                frame_failures += 1
                continue
            if result.get("truncated") is True or len(result["excerpt"]) > 3900 or len(result["links"]) > 60:
                content_truncated = True
            texts.append(result["excerpt"][:3900])
            for item in result["links"][:60]:
                if isinstance(item,list) and len(item)==2 and all(isinstance(x,str) for x in item):
                    links.append(item)
                else:
                    frame_failures += 1
        except Exception:
            frame_failures += 1
    excerpt = "\n".join(x for x in texts if x)
    content_truncated = content_truncated or len(excerpt) > 3900 or len(links) > 100
    excerpt = excerpt[:3900]
    # DOM-first. Only an explicit request, empty/very short usable text and a
    # visible standalone canvas; no whole-page, password/form/account screenshots.
    if vision and len(excerpt.strip()) < 60 and policy.allows(page.url):
        if await page.locator('form,input,[contenteditable],iframe,[role="dialog"],dialog').count() == 0:
            canvases = page.locator("canvas")
            for n in range(min(await canvases.count(),2)):
                canvas = canvases.nth(n)
                if not await canvas.is_visible(): continue
                box = await canvas.bounding_box()
                if not box or not (32 <= box["width"] <= 1024 and 24 <= box["height"] <= 768): continue
                try:
                    png = await canvas.screenshot(type="jpeg",quality=55,timeout=1800)
                except Exception:
                    action_failures += 1
                    break
                if len(png) <= 180_000:
                    image = base64.b64encode(png).decode("ascii")
                break
    return dict(excerpt=excerpt,links=links[:100],image=image,steps=steps,
                action_failures=action_failures,frame_failures=frame_failures,
                frames_omitted=int(frames_omitted), content_truncated=int(content_truncated),
                dom_unsettled=dom_unsettled, dom_samples=dom_samples)


async def live_read(url, chrome, home, *, vision=False, lab_origin=None):
    from playwright.async_api import async_playwright
    policy = OriginPolicy(url, lab_origin=lab_origin)
    launcher = isolated_launcher(home, chrome)
    async with Broker(policy) as broker, async_playwright() as pw:
        try:
            browser = await pw.chromium.launch(executable_path=launcher, chromium_sandbox=True,
                headless=True, timeout=10000, args=["--disable-background-networking","--disable-quic",
                    "--host-resolver-rules=MAP * ~NOTFOUND","--disable-extensions"])
        except Exception as exc:
            raise IsolationUnavailable("Isolated browser launch failed") from exc
        context = None
        try:
            context = await browser.new_context(accept_downloads=False,service_workers="block",
                                               viewport={"width":1024,"height":768})
            async def route(r):
                req = r.request
                data = await broker.fetch(req.url, req.method, req.resource_type)
                try:
                    if data is None:
                        await r.abort()
                    else:
                        await r.fulfill(**data)
                except Exception:
                    if data is not None:
                        broker.denied += 1
                        broker.unavailable += 1
                    # A frame may have closed. Never use continue_(), which
                    # would bypass the broker's public GET / SSRF policy.
            async def close_socket(ws):
                broker.denied += 1
                await ws.close()
            await context.route("**/*",route)
            await context.route_web_socket("**/*",close_socket)
            page = await context.new_page()
            page.on("dialog",lambda d: d.dismiss())
            page.on("popup",lambda p: p.close())
            await page.goto(url,wait_until="domcontentloaded",timeout=9000)
            if not policy.allows(page.url):
                raise ValueError("Navigation refused")
            result = await collect(page,policy,vision)
            result["requests"] = broker.requests
            result["denied"] = min(broker.denied, MAX_DIAGNOSTIC_COUNT)
            result["capped"] = min(broker.capped, MAX_DIAGNOSTIC_COUNT)
            result["unavailable"] = min(broker.unavailable, MAX_DIAGNOSTIC_COUNT)
            return result
        finally:
            try:
                if context is not None: await context.close()
            finally:
                await browser.close()


async def worker(python, chrome, url, vision):
    # Capture only bounded JSON on a pipe; no screenshot file ever written.
    with tempfile.TemporaryDirectory(prefix="super-live-") as home:
        env = dict(HOME=home,TMPDIR=home,PATH="/usr/local/bin:/usr/bin:/bin",
                   CHROMIUM_BINARY=chrome, LANG="C.UTF-8", PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD="1")
        proc = await asyncio.create_subprocess_exec(python,"-I",str(Path(__file__).resolve()),
            cwd=home,env=env,stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,start_new_session=True)
        try:
            out,_ = await proc.communicate(json.dumps(dict(url=url,vision=vision)).encode())
            if proc.returncode == 78:
                raise IsolationUnavailable("Browser isolation unavailable")
            if proc.returncode or len(out)>340_000: raise ValueError("Isolated live worker unavailable")
            result = json.loads(out)
            if not isinstance(result,dict): raise ValueError("Invalid worker result")
            return result
        finally:
            # Kill all descendants even when request is cancelled/time-limited.
            try: os.killpg(proc.pid,signal.SIGKILL)
            except ProcessLookupError: pass
            await proc.wait()


async def main():
    from importlib.metadata import version
    if version("playwright") != "1.62.0": raise RuntimeError("Unexpected Playwright version")
    args = json.loads(sys.stdin.buffer.read(1024))
    if set(args)!={"url","vision"} or type(args["vision"]) is not bool:
        raise ValueError("Invalid worker request")
    # No API/environment switch permits a test origin in this entry point.
    result = await live_read(args["url"],os.environ["CHROMIUM_BINARY"],os.environ["HOME"],vision=args["vision"])
    sys.stdout.write(json.dumps(result,ensure_ascii=False))
if __name__=="__main__":
    try:
        asyncio.run(main())
    except IsolationUnavailable:
        sys.exit(78)

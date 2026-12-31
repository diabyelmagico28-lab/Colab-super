"""Independent, read-only boundary probes on d40ee75. No external services or user secrets."""
import asyncio
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from urllib.parse import quote_plus

from aiohttp import web
from backend.advanced_browser import collect, OriginPolicy, EXTRACT
from backend.remote_reader import RemoteReader, live_diagnostics
from backend.log_redaction import redact
from backend.isolated_repair import repair_snapshot, HARNESS, _process, _module
from backend.task_notices import TaskPublisher

URL = "https://public.example/a"
CONF = dict(COLAB_BROWSER_USE_LIVE_PYTHON=sys.executable,
            COLAB_BROWSER_USE_CHROME=sys.executable,
            COLAB_BROWSER_USE_HOSTS="public.example",
            COLAB_BROWSER_USE_DYNAMIC_HOSTS="public.example",
            COLAB_BROWSER_USE_LIVE_HOSTS="public.example")
SECRET = "fixture-sensitive-marker"
COUNTS = dict(requests=2, denied=0, capped=0, unavailable=0,
              steps=3, action_failures=0, frame_failures=0,
              frames_omitted=0, content_truncated=0)

class EncodedDiagnostics(unittest.IsolatedAsyncioTestCase):
    async def test_url_form_encoded_header_does_not_pass_sensitive_marker_to_caller(self):
        # Actual endpoint processing, simulated browser worker. URL form encoding
        # commonly serializes spaces as '+'. No real credentials are used.
        source=quote_plus("Cookie : sid="+SECRET)
        reader=RemoteReader(SimpleNamespace(epoch="e"))
        request=dict(epoch="e",step="b"*32,profile="browser-chat",action="live",url=URL,vision=False)
        payload=dict(excerpt=source,links=[],image=None,**COUNTS)
        with patch.dict(os.environ,CONF),patch("backend.advanced_browser.worker",AsyncMock(return_value=payload)):
            article=(await reader.call(request))["article"]
        leaked=SECRET in article["source_excerpt"]
        print("Synthetic form-encoded header marker survives endpoint:",leaked)
        self.assertFalse(leaked)

    async def test_regular_encoded_header_is_redacted(self):
        from urllib.parse import quote
        self.assertNotIn(SECRET,redact(quote("Cookie: sid="+SECRET,safe="")))

    async def test_stale_epoch_is_rejected_before_worker(self):
        reader=RemoteReader(SimpleNamespace(epoch="new"))
        request=dict(epoch="old",step="a"*32,profile="browser-chat",action="live",url=URL,vision=False)
        worker=AsyncMock()
        with patch.dict(os.environ,CONF),patch("backend.advanced_browser.worker",worker):
            with self.assertRaises(web.HTTPConflict): await reader.call(request)
        worker.assert_not_called()
        self.assertEqual(reader.running, {})

class UnstablePage(unittest.IsolatedAsyncioTestCase):
    async def test_never_settled_dom_is_reported_partial(self):
        # Actual production settle/collect/diagnostics, mocked browser's DOM:
        # every sampled text differs, no request denials or other failures.
        class Empty:
            def filter(self, **kw): return self
            async def count(self): return 0
        class Frame:
            url=URL
            def locator(self, selector): return Empty()
            async def evaluate(self, expression):
                assert expression==EXTRACT
                return dict(excerpt="Changing live content",links=[],truncated=False)
        class Page:
            url=URL
            def __init__(self): self.frames=[Frame()]; self.samples=0
            async def evaluate(self, expr):
                if "scrollBy" in expr: return None
                self.samples+=1
                return [f"changing-{self.samples}",1000+self.samples]
        page=Page()
        with patch("backend.advanced_browser.asyncio.sleep",AsyncMock()):
            data=await collect(page,OriginPolicy(URL),False)
        diag=live_diagnostics({**COUNTS,**data})
        print("DOM samples",page.samples,"partial",diag["partial"],"reason codes",diag["reasons"])
        self.assertGreaterEqual(page.samples,6)
        self.assertTrue(diag["partial"],"unstable content returned as complete after bounded settling time")

SOURCES=["invoice.py"]
SELECTED=["tests/test_invoice.py"]
HOLDOUT=["tests/test_holdout.py"]
BAD_SRC="def invoice(units):\n    return units * 2 - 3\n"
# Two selected cases, with an equivalent holdout file changed only by a comment.
# Arithmetic overfit rather than a literal lookup map; no external code or model.
TEST="import unittest\nfrom invoice import invoice\nclass Bills(unittest.TestCase):\n    def test_small(self):\n        self.assertEqual(invoice(2),9)\n    def test_large(self):\n        self.assertEqual(invoice(5),18)\n"
GOOD="def invoice(units):\n    return 3 * units + 3\n"
OVERFIT="def invoice(units):\n    return 3 * units + 3 + (units - 2) * (units - 5)\n"
FILES={"invoice.py":BAD_SRC,SELECTED[0]:TEST,HOLDOUT[0]:"# same selected cases, comment only\n"+TEST}
class ExactFixtureRunner:
    def __init__(self): self.roots=[]
    async def run(self,root,tests):
        actual={str(p.relative_to(root)):p.read_text() for p in root.rglob("*.py")}
        self.roots.append(root.parent)
        assert tests in (SELECTED,HOLDOUT)
        assert actual in [dict({"invoice.py":s},**{tests[0]:FILES[tests[0]]}) for s in (BAD_SRC,GOOD,OVERFIT)]
        harness=root.parent/"runner.py"; harness.write_text(HARNESS)
        return await _process([sys.executable,"-I","-S","-B",str(harness),str(root),*map(_module,tests)],root,8)
class RedundantHoldout(unittest.IsolatedAsyncioTestCase):
    async def test_semantically_duplicate_holdout_cannot_certify_overfit(self):
        fixture=ExactFixtureRunner()
        async def propose(*args): return {"invoice.py":OVERFIT}
        result=await repair_snapshot(FILES.copy(),SOURCES,SELECTED,propose,
                                     runner=fixture,verification_tests=HOLDOUT,max_attempts=1)
        self.assertTrue(all(not p.exists() for p in fixture.roots))
        with tempfile.TemporaryDirectory(prefix="domain-holdout-") as tmp:
            Path(tmp,"invoice.py").write_text(OVERFIT)
            checked=subprocess.run([sys.executable,"-I","-S","-B","-c",
                "import sys;sys.path.insert(0,sys.argv[1]);from invoice import invoice;assert invoice(3)==12",tmp],
                cwd=tmp,env={"PATH":os.defpath,"LANG":"C.UTF-8"},capture_output=True,timeout=5)
        print("Semantic duplicate holdout engine status:",result["status"],
              "independentlyVerified:",result.get("independentlyVerified"),
              "unseen authored test exit:",checked.returncode)
        self.assertNotEqual(checked.returncode,0)
        self.assertNotEqual(result["status"],"review",
                            "duplicate-by-semantics selected and holdout tests certify arithmetic overfit")

class NotificationQueue(unittest.IsolatedAsyncioTestCase):
    async def test_queue_backpressure_and_close_are_visible(self):
        class WaitingResponse:
            async def __aenter__(self): await asyncio.Event().wait()
            async def __aexit__(self,*args): pass
        class Client:
            def post(self,*args,**kwargs): return WaitingResponse()
        p=TaskPublisher(dict(COLAB_NTFY_ENABLED="1", COLAB_NTFY_URL="https://notice.invalid/"+("x"*24),
                             COLAB_NTFY_TOKEN="fixture-only-token"))
        p.start(Client())
        for _ in range(35): p.enqueue("done")
        self.assertEqual(p.snapshot()["dropped"],3)
        self.assertEqual(p.snapshot()["state"],"queue_full")
        await asyncio.sleep(0)
        await p.close()
        self.assertEqual(p.snapshot()["dropped"],35)
        self.assertEqual(p.snapshot()["state"],"unavailable")
        self.assertIsNone(p.task)
        self.assertTrue(p.queue.empty())
        print("Queue overload/shutdown: all 35 undelivered fixtures counted; no real notification")
if __name__=="__main__": unittest.main(verbosity=2)

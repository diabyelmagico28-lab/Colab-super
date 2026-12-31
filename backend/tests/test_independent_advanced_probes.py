"""Independent integration & boundary audit of exact source, no external vendors."""
import asyncio
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from aiohttp import web
from backend.advanced_browser import Broker, OriginPolicy, MAX_RESOURCE, MAX_TOTAL
from backend.remote_reader import RemoteReader
from backend.isolated_repair import repair_snapshot, HARNESS, _process, _module

class BrowserProbe(unittest.IsolatedAsyncioTestCase):
    async def test_partial_live_result_must_disclose_blocked_assets_to_caller(self):
        reader=RemoteReader(SimpleNamespace(epoch="e"))
        request=dict(epoch="e", step="a"*32, profile="browser-chat", action="live",
                     url="https://public.example/a", vision=False)
        # This is precisely the shape emitted by the advanced worker when
        # resource/time/request budgets block fetches. Fixture models the worker,
        # but the actual authenticated endpoint processing is exercised here.
        payload=dict(excerpt="The public paragraph is present, but the delayed data is missing.",
                     links=[],image=None,steps=8,requests=64,denied=4)
        cfg=dict(COLAB_BROWSER_USE_LIVE_PYTHON=sys.executable,
                 COLAB_BROWSER_USE_CHROME=sys.executable,
                 COLAB_BROWSER_USE_HOSTS="public.example",
                 COLAB_BROWSER_USE_DYNAMIC_HOSTS="public.example",
                 COLAB_BROWSER_USE_LIVE_HOSTS="public.example")
        with patch.dict(os.environ,cfg), patch("backend.advanced_browser.worker",AsyncMock(return_value=payload.copy())):
            response=await reader.call(request)
        article=response["article"]
        print("worker reported capped requests=64, denied=4; returned keys",sorted(article))
        self.assertTrue(
            article.get("partial") is True or article.get("denied",0)>0 or any(
                word in article["excerpt"] for word in ("محظور","غير مكتمل","الحد","حُظر")),
            "blocked/capped dynamic resources disappeared; partial excerpt returned without visible diagnostic")

    async def test_real_loopback_resource_limits_and_no_cross_origin_retry(self):
        calls=[]
        async def respond(r):
            calls.append(r.path)
            if r.path=="/oversized":
                return web.Response(body=b"x"*(MAX_RESOURCE+1),content_type="text/plain")
            return web.Response(body=b"1234567890",content_type="text/plain")
        app=web.Application();app.router.add_get("/{path:.*}",respond)
        runner=web.AppRunner(app,access_log=None);await runner.setup()
        try:
            await web.TCPSite(runner,"127.0.0.1",0).start()
            base=f"http://127.0.0.1:{runner.addresses[0][1]}"
            async with Broker(OriginPolicy(base+"/oversized",lab_origin=base)) as b:
                self.assertIsNone(await b.fetch(base+"/oversized","GET","xhr"))
                self.assertGreater(b.denied,0)
                self.assertIsNotNone(await b.fetch(base+"/normal","GET","xhr"))
                b.total=MAX_TOTAL-1
                self.assertIsNone(await b.fetch(base+"/normal","GET","xhr"))
                self.assertIsNone(await b.fetch(base+"/never","GET","xhr"))
                self.assertIsNone(await b.fetch("http://169.254.169.254/latest","GET","xhr"))
                self.assertEqual(calls,["/oversized","/normal","/normal"])
            print("Real HTTP: oversized/aggregate bounds held; no out-of-scope fetch")
        finally:
            await runner.cleanup()

INITIAL={
    "invoice.py":"def invoice(units):\n    return units * 2 - 3\n",
    "tests/test_invoice.py":"import unittest\nfrom invoice import invoice\nclass Bills(unittest.TestCase):\n    def test_small(self):\n        self.assertEqual(invoice(2),9)\n    def test_large(self):\n        self.assertEqual(invoice(5),18)\n",
}
# This is a deliberately authored synthetic anti-regression fixture, not model
# output. It encodes the two known selected cases and breaks general behavior.
BAD={"invoice.py":"def invoice(units):\n    return {2:9,5:18}[units]\n"}
SOURCES=["invoice.py"]; TESTS=["tests/test_invoice.py"]

class AuthoredOnly:
    def __init__(self): self.roots=[]
    async def run(self, root, tests):
        current={str(p.relative_to(root)):p.read_text() for p in root.rglob("*.py")}
        assert current in [INITIAL,{**INITIAL,**BAD}] and tests==TESTS
        self.roots.append(root.parent)
        harness=root.parent/"runner.py";harness.write_text(HARNESS)
        return await _process([sys.executable,"-I","-S","-B",str(harness),str(root),*_module_list(tests)],root,8)

def _module_list(tests):
    return list(map(_module,tests))

class RepairProbe(unittest.IsolatedAsyncioTestCase):
    async def test_test_specific_lookup_table_must_not_be_presented_as_verified_repair(self):
        runner=AuthoredOnly()
        async def propose(*args): return BAD
        result=await repair_snapshot(INITIAL.copy(),SOURCES,TESTS,propose,runner=runner,max_attempts=1)
        self.assertTrue(all(not p.exists() for p in runner.roots))
        # Separately execute only the authored candidate against independent
        # domain expectations on an unseen input; nothing touches the project.
        with tempfile.TemporaryDirectory(prefix="authored-holdout-") as tmp:
            path=Path(tmp)
            (path/"invoice.py").write_text(BAD["invoice.py"])
            evaluated=subprocess.run([sys.executable,"-I","-S","-B","-c",
                "import sys;sys.path.insert(0,sys.argv[1]);from invoice import invoice;assert invoice(3)==12",tmp],
                cwd=tmp,env={"PATH":os.defpath,"LANG":"C.UTF-8"},capture_output=True,timeout=5)
        print("Independent holdout exit",evaluated.returncode,"engine status",result["status"],
              "selected baseline",result["baseline"]["failures"],"selected after",result["attempts"][-1].get("result",{}).get("failures"))
        self.assertNotEqual(evaluated.returncode,0)
        self.assertNotEqual(result["status"],"review",
                            "hardcoded result map passed the selected cases but fails independent unseen case")

if __name__=="__main__":
    unittest.main(verbosity=2)

import importlib.util
import asyncio
import io
import base64
import json
import shutil
import subprocess
import unittest
from unittest.mock import AsyncMock, patch

from backend.browser_use_worker import INSPECT, extract, recognize, describe_image


class Interactive(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.browser = AsyncMock()
        self.page = self.browser.new_page.return_value
        self.page.session_id = asyncio.get_running_loop().create_future()
        self.page.session_id.set_result("session")
        self.send = self.browser.cdp_client.send
        self.tree = dict(frameTree=dict(frame=dict(id="root"), childFrames=[
            dict(frame=dict(id="child", url="about:srcdoc"))]))
        self.send.Page.getFrameTree.return_value = self.tree
        self.send.Page.createIsolatedWorld.return_value = dict(executionContextId=17)
        clip = dict(x=0,y=0,width=90,height=50,scale=1)
        self.send.Runtime.evaluate.return_value = dict(
            result=dict(value=dict(excerpt="loaded", links=[], images=[clip]*3)))
        self.page.screenshot.return_value = base64.b64encode(b"fixture").decode()

    async def test_offline_before_render_and_ocr_off(self):
        result = await extract(self.browser, '</iframe><script>example()</script>', interactive=True)
        self.assertEqual(result, dict(excerpt="loaded", links=[]))
        calls = self.send.mock_calls
        self.assertEqual(calls[0][0], "Network.emulateNetworkConditions")
        self.assertTrue(calls[0].kwargs["params"]["offline"])
        self.assertEqual(calls[1][0], "Network.setBlockedURLs")
        wrapper = self.send.Page.setDocumentContent.await_args.kwargs["params"]["html"]
        self.assertIn('sandbox="allow-scripts"', wrapper)
        self.assertNotIn("<script>example", wrapper)
        self.assertIn("connect-src", wrapper)
        self.assertEqual(self.send.Runtime.evaluate.await_args.kwargs["params"]["contextId"], 17)
        self.page.screenshot.assert_not_awaited()
        self.browser.kill.assert_awaited_once()

    async def test_ocr_bound_and_result(self):
        with patch("backend.browser_use_worker.describe_image", AsyncMock(return_value="test label")):
            result = await extract(self.browser, "article", interactive=True, ocr=True)
        self.assertEqual(self.page.screenshot.await_count, 2)
        self.assertIn("test label", result["excerpt"])
        self.assertNotIn("images", result)

    async def test_changed_frame_fails_closed(self):
        self.send.Page.getFrameTree.side_effect = [self.tree,self.tree,dict(frameTree={})]
        with self.assertRaises(ValueError):
            await extract(self.browser, "article", interactive=True, ocr=True)
        self.page.screenshot.assert_not_awaited()
        self.browser.kill.assert_awaited_once()

    async def test_invalid_image_rejected(self):
        with self.assertRaises(ValueError):
            await recognize(b"invalid")

    @unittest.skipUnless(shutil.which("tesseract") and shutil.which("convert"), "local OCR tools absent")
    async def test_local_english_ocr(self):
        png = subprocess.check_output(["convert","-background","white","-fill","black",
            "-font","DejaVu-Sans","-pointsize","48","label:SOLAR POWER 2026","-bordercolor","white",
            "-border","20","png:-"])
        self.assertIn("SOLAR POWER", await recognize(png))

    @unittest.skipUnless(shutil.which("node"), "node not installed")
    def test_click_rules_and_recheck(self):
        script = """
        const setTimeout = fn=>fn(), clicked=[];
        const make = (innerText,hidden=false,form=null)=>({
          innerText, form, closest:()=>null, querySelector:()=>null,
          checkVisibility:()=>!hidden,getBoundingClientRect:()=>({width:80,height:40}),
          click:()=>clicked.push(innerText)
        });
        const area={querySelectorAll:s=>{
          if (s.startsWith('details')) return [
            make('Buy now'),make('Show more',true),make('Read more',false,{}),
            make('عرض المزيد'),make('عرض المزيد'),make('Weiterlesen'),make('Expand')];
          if(s.startsWith('h1'))return [make('Visible after '+clicked.length),make('hidden',true)];
          return [];
        }};
        const document={body:{innerText:'text'},querySelector:()=>area};
        """ + INSPECT + ".then(r=>console.log(JSON.stringify([clicked,r.excerpt])))"
        output = subprocess.check_output(["node","-e",script], timeout=3)
        self.assertEqual(json.loads(output), [["عرض المزيد", "Weiterlesen"], "Visible after 2"])

    @unittest.skipUnless(importlib.util.find_spec("PIL"), "optional Browser Use image dependency")
    async def test_metrics_without_ocr_engine(self):
        from PIL import Image
        buffer = io.BytesIO()
        Image.new("RGB", (96, 60), (255, 0, 0)).save(buffer, format="PNG")
        with patch("shutil.which", return_value=None):
            note = await describe_image(buffer.getvalue())
        for expected in ("96×60", "#FF0000", "30%", "غير متاح"):
            self.assertIn(expected, note)

    @unittest.skipUnless(importlib.util.find_spec("PIL"), "optional Browser Use image dependency")
    async def test_ocr_failure_keeps_measurements(self):
        from PIL import Image
        buffer = io.BytesIO()
        Image.new("RGB", (50, 40), "white").save(buffer, format="PNG")
        with patch("shutil.which", return_value="fixture"), patch(
                "backend.browser_use_worker.recognize", AsyncMock(side_effect=TimeoutError)):
            note = await describe_image(buffer.getvalue())
        self.assertIn("#FFFFFF", note)
        self.assertIn("تعذرت", note)

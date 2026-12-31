"""Optional isolated Browser Use process for static and offline interactive reading."""
import asyncio
import json
import os
import sys
from pathlib import Path

# A detached template parses HTML without executing scripts or fetching subresources.
EXTRACT = r"""(html) => {
  const template = document.createElement('template');
  template.innerHTML = html;
  const root = template.content;
  root.querySelectorAll('script,style,noscript,iframe,form,input,select,textarea,button,object,embed,svg,template,[contenteditable],[hidden],[inert],[aria-hidden="true"],[style]').forEach(n=>n.remove());
  const area = root.querySelector('article,main') || root;
  const text = n => n.textContent.replace(/\s+/g,' ').trim();
  const excerpt = Array.from(area.querySelectorAll('h1,h2,h3,p')).slice(0,100)
    .map(text).filter(Boolean).join('\n').slice(0,4000);
  const links = Array.from(area.querySelectorAll('a[href]:not([download])')).slice(0,100)
    .filter(a=>a.getAttribute('href').length<=480)
    .map(a=>[a.getAttribute('href'),text(a).slice(0,100)]);
  return {excerpt,links};
}"""



# CDP isolated world: no JS supplied by the user, model, or remote response.
INSPECT = r"""(async () => {
  const sleep = ms => new Promise(resolve => setTimeout(resolve,ms));
  const visible = n => {
    if (n.closest('form,[contenteditable],[hidden],[inert],[aria-hidden="true"],[role="dialog"]')) return false;
    const r=n.getBoundingClientRect();
    return r.width>0 && r.height>0 && n.checkVisibility({checkOpacity:true,checkVisibilityCSS:true});
  };
  const articles = () => document.querySelector('article,main') || document.body;
  const label = n => (n.innerText||'').trim().replace(/\s+/g,' ');
  const used=new Set();
  const settle=async () => {
    let last='', stable=0;
    for(let i=0;i<12;i++){
      await sleep(100);
      const now=(document.body?.innerText||'').slice(0,8000);
      stable=now===last ? stable+1 : 0;
      if (now && stable>=3 && i>=5) return;
      last=now;
    }
  };
  await settle();
  for(let count=0;count<2;count++){
    const area=articles();
    if(!area)break;
    const controls=Array.from(area.querySelectorAll('details:not([open]) > summary,button[type="button"][aria-expanded="false"]')).slice(0,60);
    const target=controls.find(n=>visible(n) && !n.closest('a,[role="link"]') && !n.form &&
      !n.querySelector('a,input,button,select,textarea') && !used.has(label(n)) &&
      /^(show more|read more|expand|mehr anzeigen|weiterlesen|عرض المزيد|اقرأ المزيد)$/i.test(label(n)));
    if(!target)break;
    used.add(label(target));
    target.click();
    await settle();
  }
  const area=articles();
  const nodes=selector=>Array.from(area.querySelectorAll(selector)).slice(0,150).filter(visible);
  const images=nodes('img,canvas').filter(n=>n.tagName==='CANVAS' || (n.complete && n.naturalWidth>0)).map(n=>{
    const r=n.getBoundingClientRect();
    const x=Math.max(0,r.left), y=Math.max(0,r.top);
    return {x,y,width:Math.min(innerWidth,r.right)-x,height:Math.min(innerHeight,r.bottom)-y,scale:1};
  }).filter(r=>r.width>=32 && r.height>=24).slice(0,2);
  return {
    excerpt:nodes('h1,h2,h3,p,li').map(label).filter(Boolean).join('\n').slice(0,3900),
    links:nodes('a[href]:not([download])').filter(a=>a.getAttribute('href').length<=480)
      .slice(0,100).map(a=>[a.getAttribute('href'),label(a).slice(0,100)]),
    images
  };
})()"""


async def recognize(png):
    import re
    import shutil
    executable = shutil.which("tesseract")
    if not executable or len(png) > 6_000_000 or not png.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("OCR requires Tesseract and a bounded PNG")
    proc = await asyncio.create_subprocess_exec(
        executable, "stdin", "stdout", "-l", "eng+ara+deu", "--psm", "6",
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
    try:
        stdout, _ = await asyncio.wait_for(proc.communicate(png), 4)
        if proc.returncode:
            raise ValueError("OCR failed")
        text = re.sub(r"\s+", " ", stdout.decode("utf-8")).strip()
        return text[:600]
    finally:
        if proc.returncode is None:
            proc.kill()
            await proc.wait()


async def describe_image(png):
    import io
    import shutil
    from PIL import Image, ImageStat
    if len(png) > 6_000_000:
        raise ValueError("Image too large")
    with Image.open(io.BytesIO(png), formats=["PNG"]) as image:
        width, height = image.size
        if not (0 < width <= 4096 and 0 < height <= 3200 and width * height <= 4_000_000):
            raise ValueError("Invalid dimensions")
        sample = image.convert("RGB")
        sample.thumbnail((128, 128))
        luminance = round(ImageStat.Stat(sample.convert("L")).mean[0] * 100 / 255)
        colors = sample.quantize(colors=8)
        _, index = max(colors.getcolors())
        palette = colors.getpalette()
        dominant = bytes(palette[index*3:index*3+3]).hex().upper()
    note = f"الجزء المرئي من الصورة {width}×{height} بكسل، السطوع {luminance}%، اللون الغالب #{dominant}"
    if not shutil.which("tesseract"):
        return note + "، محرك OCR غير متاح"
    try:
        text = await recognize(png)
    except (TimeoutError, OSError, ValueError):
        return note + "، تعذرت قراءة النص"
    return note + ("، نص OCR التقريبي — " + text if text else "، لم يُكتشف نص")


async def inspect_page(browser, page, source, ocr):
    import base64
    import html
    sid = await page.session_id
    send = browser.cdp_client.send
    await send.Network.emulateNetworkConditions(
        params=dict(offline=True, latency=0, downloadThroughput=0, uploadThroughput=0), session_id=sid)
    await send.Network.setBlockedURLs(params=dict(urls=["http://*", "https://*", "file://*", "ws://*", "wss://*"]),
                                      session_id=sid)
    frame = (await send.Page.getFrameTree(session_id=sid))["frameTree"]["frame"]["id"]
    policy = ("default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
              "img-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'; frame-src 'none'")
    doc = f'<meta http-equiv="Content-Security-Policy" content="{policy}">' + source
    wrapper = ('<style>body{margin:0}iframe{border:0;width:100vw;height:100vh}</style>'
               '<iframe sandbox="allow-scripts" srcdoc="' + html.escape(doc, quote=True) + '"></iframe>')
    await send.Page.setDocumentContent(params=dict(frameId=frame, html=wrapper), session_id=sid)

    async def child():
        tree = (await send.Page.getFrameTree(session_id=sid))["frameTree"]
        frames = tree.get("childFrames", [])
        if len(frames) == 1 and frames[0]["frame"]["url"] == "about:srcdoc":
            return frames[0]["frame"]["id"]

    for _ in range(20):
        child_id = await child()
        if child_id:
            break
        await asyncio.sleep(0.05)
    else:
        raise ValueError("Missing isolated document")
    context = await send.Page.createIsolatedWorld(params=dict(frameId=child_id, worldName="super-reader"),
                                                  session_id=sid)
    response = await send.Runtime.evaluate(params=dict(expression=INSPECT, awaitPromise=True,
        returnByValue=True, contextId=context["executionContextId"]), session_id=sid)
    if "exceptionDetails" in response or await child() != child_id:
        raise ValueError("Changed document")
    result = response["result"]["value"]
    images = result.pop("images")
    if ocr:
        notes = []
        for clip in images[:2]:
            if not (32 <= clip["width"] <= 2048 and 24 <= clip["height"] <= 1600 and clip["scale"] == 1):
                continue
            png = base64.b64decode(await page.screenshot(format="png", clip=clip), validate=True)
            if await child() != child_id:
                raise ValueError("Changed image source")
            notes.append(await describe_image(png))
        if notes:
            result["excerpt"] = "\n".join(notes + [result["excerpt"]])[:3900]
    return result


async def extract(browser, html, *, interactive=False, ocr=False):
    try:
        await browser.start()
        page = await browser.new_page()
        if interactive:
            return await inspect_page(browser, page, html, ocr)
        return json.loads(await page.evaluate(EXTRACT, html))
    finally:
        await browser.kill()


async def main():
    from importlib.metadata import version
    if version("browser-use") != "0.13.14":
        raise RuntimeError("Unexpected Browser Use version")
    from browser_use import BrowserSession
    home = Path(os.environ["HOME"])
    browser = BrowserSession(headless=True, executable_path=os.environ["CHROMIUM_BINARY"],
                             chromium_sandbox=True, enable_default_extensions=False,
                             user_data_dir=str(home / "profile"), args=["--disable-background-networking", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost"])
    result = await extract(browser, sys.stdin.buffer.read(1_048_577).decode("utf-8"),
                           interactive=os.getenv("SUPER_INTERACTIVE") == "1", ocr=os.getenv("SUPER_OCR") == "1")
    (home / "result.json").write_text(json.dumps(result), encoding="utf-8")


if __name__ == "__main__":
    asyncio.run(main())

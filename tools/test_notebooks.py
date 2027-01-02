import nbformat, ast, asyncio, os, tempfile, sys
from pathlib import Path

from contextlib import contextmanager
from types import ModuleType
from unittest.mock import patch


@contextmanager
def notebook_display_fixture():
    # The CI launcher has no Jupyter frontend. Capture the actual generated
    # HTML at the display boundary (not the backend, signed grant or transport).
    # This keeps the headless integration test portable and verifies status
    # without making IPython a production server dependency.
    displayed = []
    class FixtureHTML:
        def __init__(self, data):
            assert isinstance(data, str)
            self.data = data
    def fixture_display(value):
        assert isinstance(value, FixtureHTML)
        displayed.append(value.data)
    ipython = ModuleType("IPython")
    ipython.__path__ = []
    ipython_display = ModuleType("IPython.display")
    ipython_display.HTML = FixtureHTML
    ipython_display.display = fixture_display
    ipython.display = ipython_display
    with patch.dict(sys.modules, {"IPython": ipython, "IPython.display": ipython_display}), \
         patch.dict(os.environ, {"COLAB_TUNNEL_MODE":"off", "COLAB_AUTO_PAIR":"0", "COLAB_KEEP_ALIVE":"0"}):
        yield displayed


def assert_local_status(cards, token, count):
    assert len(cards) == count, "missing or duplicated headless notebook status"
    for card in cards:
        assert "نجح التشغيل المحلي. الهاتف غير متصل." in card
        assert token not in card and "colabsuper://pair" not in card



async def test(path, n):
    doc = nbformat.read(path, 4)
    nbformat.validate(doc)
    g = {"input": lambda *a: ""}

    async def cell(i):
        code = compile(doc.cells[i].source, path, "exec", flags=ast.PyCF_ALLOW_TOP_LEVEL_AWAIT)
        r = eval(code, g)
        if r is not None:
            await r

    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / "nvidia-smi"
        p.write_text(
            "#!/bin/sh\n" + "".join(f'echo "{i}, GPU-{i}, Test, 15360, 12000"\n' for i in range(n))
        )
        p.chmod(0o700)
        os.environ["PATH"] = d + ":" + os.environ["PATH"]
        import socket

        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        doc.cells[1].source = doc.cells[1].source.replace("port = 8787", f"port = {port}")
        for key in [
            "COLAB_MODEL_MANIFEST",
            "COLAB_MODEL_DIR",
            "COLAB_LLAMA_BIN",
            "COLAB_LLAMA_SHA256",
            "OLLAMA_MODEL",
            "COLAB_PROVIDERS",
            "COLAB_ALLOW_GENERATION",
            "COLAB_NTFY_ENABLED",
            "COLAB_NTFY_URL",
            "COLAB_NTFY_TOKEN",
        ]:
            os.environ.pop(key, None)
        try:
            await cell(1)
            await cell(3)
            assert g["notice_env"]() == {}
            s = g["S"]
            pid = s["process"].pid
            epoch = s["epoch"]
            for k in g["hashes"]:
                assert (Path(k)).read_bytes() == (g["root"] / k).read_bytes()
            await cell(1)
            await cell(3)
            assert s["process"].pid == pid
            with notebook_display_fixture() as cards:
                await cell(5)
                assert_local_status(cards, s["token"], 1)
            for op in [
                g["link"]("http://example.invalid"),
                g["check"](g["local"], "x" * 32),
                g["link"]("https://127.0.0.1:1"),
            ]:
                try:
                    await op
                except (RuntimeError, OSError) as e:
                    print(type(e).__name__, str(e)[:50])
                else:
                    raise AssertionError()
            assert s["public"] == None
            await cell(9)
            # Explicit invalid optional configuration must not kill the
            # notebook server, and must be visible in authenticated inventory.
            os.environ.update(COLAB_NTFY_ENABLED="1", COLAB_NTFY_URL="https://notice.fixture.invalid/short",
                              COLAB_NTFY_TOKEN="fixture-only-placeholder-token")
            await cell(3)
            assert s["epoch"] != epoch
            import aiohttp, hashlib, hmac
            scope=f"3|{s['host']}|{s['epoch']}|{g['source']}"
            auth="Bearer "+hmac.new(s["token"].encode(),("session|"+scope).encode(),hashlib.sha256).hexdigest()
            async with aiohttp.ClientSession(headers={"Authorization":auth}) as client:
                async with client.get(g["local"]+"/v1/sessions") as response:
                    assert response.status==200
                    info=await response.json()
                    assert info["notices"]["state"]=="invalid_config"
                    assert info["notices"]["lastError"]=="invalid_config"
                    assert "fixture-only-placeholder-token" not in str(info)
            print("Invalid ntfy configuration visible; notebook server still available")
            k = g["root"] / "backend/server.py"
            k.write_bytes(b"")
            try:
                g["source_check"]()
            except RuntimeError:
                pass
            else:
                raise AssertionError()
            print(path, "PASS")
        finally:
            if "stop" in g:
                g["stop"]()


assert len(list(Path("notebooks").glob("*Super_Launcher.ipynb"))) == 2
assert len(list(Path("notebooks").glob("*Super_Offline.ipynb"))) == 2
# Preserve all existing embedded/local behavior checks against the portable backup.
for i, p in enumerate(sorted(Path("notebooks").glob("*Super_Offline.ipynb")), 1):
    asyncio.run(test(str(p), i))


async def thin_test(path,n):
    import base64,hashlib,json,socket,time,urllib.request
    from unittest.mock import MagicMock,patch
    for key in ("COLAB_NTFY_ENABLED", "COLAB_NTFY_URL", "COLAB_NTFY_TOKEN", "COLAB_PUBLIC_HTTPS_ORIGIN", "COLAB_PAIRING_PRIVATE"):
        os.environ.pop(key, None)
    doc=nbformat.read(path,4);nbformat.validate(doc)
    packed=Path("notebooks/backend-bundle.zlib").read_bytes()
    git_blob=hashlib.sha1(f"blob {len(packed)}\0".encode()+packed).hexdigest()
    url="https://api.github.com/repos/diabyelmagico28-lab/Colab-super/git/blobs/"+git_blob
    blob={"sha":git_blob,"size":len(packed),"encoding":"base64","content":base64.b64encode(packed).decode()}
    response=MagicMock();response.__enter__.return_value=response;response.status=200;response.geturl.return_value=url
    response.read.return_value=json.dumps(blob).encode()
    opener=MagicMock();opener.open.return_value=response
    g={"input":lambda *a:""}
    with tempfile.TemporaryDirectory() as d:
        p=Path(d)/"nvidia-smi";p.write_text("#!/bin/sh\n"+"".join(f'echo "{i}, GPU-{i}, Test, 15360, 12000"\n' for i in range(n)));p.chmod(0o700)
        previous=os.environ["PATH"];os.environ["PATH"]=d+":"+previous
        with socket.socket() as sock:sock.bind(("127.0.0.1",0));port=sock.getsockname()[1]
        code=doc.cells[1].source.replace("port = 8787",f"port = {port}")
        async def cell():
            result=eval(compile(code,path,"exec",flags=ast.PyCF_ALLOW_TOP_LEVEL_AWAIT),g)
            if result is not None:await result
        try:
            with patch("urllib.request.build_opener",return_value=opener), notebook_display_fixture() as displayed:
                t0=time.monotonic();await cell();print(path,"thin startup seconds (mock download/display, real local API)",round(time.monotonic()-t0,2))
                assert g["S"]["process"].poll() is None
                epoch=g["S"]["epoch"];pid=g["S"]["process"].pid
                assert opener.open.call_count==1
                for k in g["hashes"]:assert Path(k).read_bytes()==(g["root"]/k).read_bytes()
                await cell();assert g["S"]["process"].pid==pid and g["S"]["epoch"]==epoch
                assert opener.open.call_count==1
                assert_local_status(displayed, g["S"]["token"], 2)
                print("Headless notebook status HTML captured twice; local-only and no pairing secret exposed")
                # Real signed notebook grant issuance and one-use redemption on
                # loopback; the public HTTPS gateway itself is not simulated as live.
                import aiohttp
                g['S']['public']='https://fixture.invalid'
                grant=await g['quick_grant']();assert 'token' not in grant
                body={k:v for k,v in grant.items() if k!='expiresIn'}
                async with aiohttp.ClientSession() as client:
                    async with client.post(g['local']+'/v1/notebook/pair/redeem',json=body) as redeemed:
                        assert redeemed.status==200 and (await redeemed.json())['token']==g['S']['token']
                    async with client.post(g['local']+'/v1/notebook/pair/redeem',json=body) as replayed:
                        assert replayed.status==410
                g['S']['public']=None
                print('Actual signed notebook grant redeemed once; replay rejected')
                # The downloaded artifact is independently checked before unpacking.
                invalid=bytearray(packed);invalid[0]^=1
                response.read.return_value=json.dumps(dict(blob,content=base64.b64encode(invalid).decode())).encode()
                try:g["load_packed"]()
                except RuntimeError:pass
                else:raise AssertionError("tampered bundle accepted")
                response.read.return_value=json.dumps(blob).encode();response.geturl.return_value="https://other.invalid/"
                try:g["load_packed"]()
                except RuntimeError:pass
                else:raise AssertionError("redirect accepted")
                print(path,"THIN PASS; actual local signed API, mocked GitHub transport; tamper and redirect rejected")
        finally:
            os.environ["PATH"]=previous
            if "stop" in g:g["stop"]()


for i,p in enumerate(sorted(Path("notebooks").glob("*Super_Launcher.ipynb")),1):
    asyncio.run(thin_test(str(p),i))

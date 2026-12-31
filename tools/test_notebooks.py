import nbformat, ast, asyncio, os, tempfile, sys
from pathlib import Path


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
            await cell(5)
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
            scope=f"2|{s['host']}|{s['epoch']}|{g['source']}"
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
for i, p in enumerate(sorted(Path("notebooks").glob("*Super_Launcher.ipynb")), 1):
    asyncio.run(test(str(p), i))

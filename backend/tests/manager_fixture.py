"""Loopback test double for the engine CLI and GPU inventory. No actual inference."""

import asyncio
import hashlib
import json
import os
import secrets
import sys
import tempfile
from pathlib import Path

from aiohttp import web
from backend.server import create_app
from backend.tests.chat_fixture import serve
from backend.tests.test_hub import ENTRY, SAMPLE

CLI = r"""#!/usr/bin/env python3
import os, sys, json
from pathlib import Path
from aiohttp import web
def arg(name):
    return sys.argv[sys.argv.index(name)+1]
assert arg("--host") == "127.0.0.1"
assert arg("--split-mode") == "layer"
assert len(arg("--tensor-split").split(",")) == 2
assert set(os.environ["CUDA_VISIBLE_DEVICES"].split(",")) == {"GPU-a","GPU-b"}
secret = Path(arg("--api-key-file")).read_text().strip()
Path(__file__).with_suffix(".pid").write_text(str(os.getpid()))
@web.middleware
async def auth(request,handler):
    if request.headers.get("Authorization") != "Bearer "+secret:
        raise web.HTTPUnauthorized()
    return await handler(request)
app=web.Application(middlewares=[auth])
async def models(request):
    return web.json_response({"data":[{"id":arg("--alias")}]})
async def stream(request):
    payload=await request.json()
    assert payload["model"]==arg("--alias")
    text="answer "+payload["messages"][-1]["content"]
    packet={"choices":[{"delta":{"content":text},"finish_reason":"stop"}]}
    return web.Response(text="data: "+json.dumps(packet)+"\n\n")
async def perf(request):
    return web.json_response({"timings":{"predicted_n":12,"predicted_per_second":6.5}})
app.router.add_get("/v1/models",models)
app.router.add_post("/v1/chat/completions",stream)
app.router.add_post("/completion",perf)
web.run_app(app,host=arg("--host"),port=int(arg("--port")),print=None)
"""


async def run(root):
    cli = root / "fake"
    cli.write_text(CLI)
    cli.chmod(0o700)
    smi = root / "nvidia-smi"
    smi.write_text("""#!/bin/sh
if test -e "$(dirname "$0")/fake.pid" && echo "$1" | grep -q compute-apps; then
  pid=$(cat "$(dirname "$0")/fake.pid")
  echo "GPU-a, $pid, 7000"
  echo "GPU-b, $pid, 7000"
else
  echo '0, GPU-a, T4, 16000, 12000'
  echo '1, GPU-b, T4, 16000, 12000'
fi
""")
    smi.chmod(0o700)
    config = root / "config.json"
    config.write_text(json.dumps([dict(ENTRY, overheadMiB=14000)]))
    folder = root / ENTRY["id"] / ENTRY["revision"]
    folder.mkdir(parents=True)
    (folder / "demo.gguf").write_bytes(SAMPLE)
    os.environ.update(
        PATH=str(root) + os.pathsep + os.environ["PATH"],
        COLAB_MODEL_MANIFEST=str(config),
        COLAB_MODEL_DIR=str(root),
        COLAB_LLAMA_BIN=str(cli),
        COLAB_LLAMA_SHA256=hashlib.sha256(cli.read_bytes()).hexdigest(),
    )
    token = secrets.token_urlsafe(32)
    runner, url = await serve(create_app("pair", token, providers={}, strict=True))
    print(url, token, flush=True)
    try:
        await asyncio.get_running_loop().run_in_executor(None, sys.stdin.readline)
    finally:
        await runner.cleanup()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d:
        asyncio.run(run(Path(d)))

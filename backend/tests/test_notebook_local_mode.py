"""Actual HTTP/server wiring, fake model CLI and GPU; no real inference."""
import ast
import asyncio
import contextlib
import io
import secrets
import sys
import unittest
from pathlib import Path
import aiohttp
from backend.contract import source_hash


class NotebookLocalMode(unittest.IsolatedAsyncioTestCase):
    async def test_interactive_only_approved_install_start_and_chat(self):
        process=await asyncio.create_subprocess_exec(sys.executable,"-m","backend.tests.manager_fixture",
            stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
        try:
            line=await asyncio.wait_for(process.stdout.readline(),15)
            url,secret=line.decode().strip().split()
            async with aiohttp.ClientSession() as client:
                async with client.get(url+"/v1/hello",params={"api":"2","nonce":secrets.token_hex(16)}) as response:
                    self.assertEqual(response.status,200)
                    hello=await response.json()
            state={"process":type("Process",(),{"poll":lambda self:process.returncode})(),
                   "host":"pair","token":secret,"epoch":hello["epoch"]}
            def require(ok,message):
                if not ok:raise RuntimeError(message)
            ns={"S":state,"source":source_hash(),"require":require,"aiohttp":aiohttp,
                "local":url,"detect":lambda:{0:(),1:()},"asyncio":asyncio,"secrets":secrets}
            exec(compile(ast.parse(Path("tools/notebooks/local_chat.py.txt").read_text()),"local-chat","exec"),ns)
            with contextlib.redirect_stdout(io.StringIO()) as output:
                await ns["notebook_model_chat"]("demo","fixture prompt",approved=False)
                self.assertNotIn("local_chat_job",state)
                result=await ns["notebook_model_chat"]("demo","fixture prompt",approved=True)
            self.assertEqual(result,"answer fixture prompt")
            self.assertIn(result,output.getvalue())
            self.assertNotIn(secret,output.getvalue())
            self.assertIsNone(state["local_chat_job"])
        finally:
            process.stdin.close()
            await asyncio.wait_for(process.wait(),15)
            self.assertEqual(process.returncode,0)
            self.assertNotIn(b"Traceback",await process.stderr.read())

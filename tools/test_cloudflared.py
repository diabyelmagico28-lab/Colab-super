"""Notebook tests with synthetic credentials and no external tunnel."""
import ast
import asyncio
import base64
import contextlib
import hashlib
import html
import io
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time
import unittest
import urllib.request
from unittest.mock import AsyncMock, MagicMock, patch
from urllib.parse import urlsplit

import aiohttp

QUICK = 'https://demo-1.trycloudflare.com'
NAMED = 'https://gateway.example.org'


class TunnelTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.proc = MagicMock()
        self.proc.poll.return_value = None
        self.proc.stdout = io.BytesIO(('INF | '+QUICK+'  |\n').encode())
        self.s = dict(process=MagicMock(), public=None, epoch='epoch',
                      host='Kaggle-host', token=secrets.token_urlsafe())
        self.s['process'].poll.return_value = None
        self.g = dict(globals(), S=self.s, root=self.root, PLATFORM='Kaggle',
                      local='http://127.0.0.1:8787')
        for name in ('run','tunnel','public'):
            path = Path('tools/notebooks/'+name+'.py.txt')
            if not path.exists():
                continue
            tree = ast.parse(path.read_text())
            tree.body = [n for n in tree.body if not isinstance(n,ast.Expr) or not isinstance(n.value,ast.Await)]
            exec(compile(tree,str(path),'exec'),self.g)
        self.g.update(check=AsyncMock(), pairing_status=MagicMock())
        self.setup = self.g['setup_public']

    def mock_start(self):
        self.g['ensure_cloudflared'] = MagicMock(return_value=self.root/'exe')
        return self.enterContext(patch('subprocess.Popen',return_value=self.proc))

    def previous(self, exit_code=None):
        old = MagicMock()
        old.poll.return_value = exit_code
        self.s.update(tunnel_process=old,tunnel_mode='quick',tunnel_origin=QUICK,public=QUICK)
        return old

    async def test_off(self):
        old = self.previous()
        with patch('subprocess.Popen') as spawn:
            self.assertFalse(await self.setup())
            spawn.assert_not_called()
        old.terminate.assert_called_once()
        self.assertIsNone(self.s['public'])
        self.assertIsNone(self.s['tunnel_process'])

    async def test_invalid(self):
        for cfg in (dict(TUNNEL_MODE='bad'),dict(TUNNEL_PROTOCOL='udp'),dict(AUTO_PAIR='yes'),
                    dict(TUNNEL_TIMEOUT='14'),dict(TUNNEL_TIMEOUT='181'),dict(TUNNEL_MODE='named'),
                    dict(TUNNEL_MODE='quick',PUBLIC_HTTPS_ORIGIN=NAMED)):
            with self.subTest(cfg=cfg),patch.dict(os.environ,{'COLAB_'+k:v for k,v in cfg.items()}):
                with self.assertRaises(RuntimeError):
                    await self.setup()

    async def test_quick_private_and_dead_restart(self):
        old = self.previous(1)
        spawn = self.mock_start()
        os.environ.update(COLAB_TUNNEL_MODE='quick',COLAB_AUTO_PAIR='1')
        self.g['show_quick_pairing']=AsyncMock()
        with patch('builtins.input',side_effect=AssertionError):
            self.assertFalse(await self.setup())
            self.g['show_quick_pairing'].assert_not_awaited()
            self.assertEqual(self.s['public'],QUICK)
            self.assertIsNot(old,self.s['tunnel_process'])
            os.environ['COLAB_PAIRING_PRIVATE']='1'
            self.assertTrue(await self.setup())
        spawn.assert_called_once()
        args=spawn.call_args.args[0]
        self.assertEqual(args[args.index('--protocol')+1],'http2')
        self.assertIn('--no-autoupdate',args)
        self.g['show_quick_pairing'].assert_awaited_once()

    async def test_named_switch(self):
        old=self.previous()
        spawn=self.mock_start()
        secret=secrets.token_urlsafe()
        os.environ.update(COLAB_TUNNEL_MODE='named',COLAB_PUBLIC_HTTPS_ORIGIN=NAMED,
                          COLAB_CLOUDFLARE_TUNNEL_TOKEN=secret,COLAB_TUNNEL_PROTOCOL='quic')
        self.assertFalse(await self.setup())
        old.terminate.assert_called_once()
        self.assertIn('quic',spawn.call_args.args[0])
        self.assertNotIn(secret,str(spawn.call_args.args))
        env=spawn.call_args.kwargs['env']
        self.assertEqual(env['TUNNEL_TOKEN'],secret)
        self.assertNotIn(self.s['token'],str(env))
        self.assertEqual(self.s['tunnel_origin'],NAMED)

    async def test_auth_abort(self):
        self.mock_start()
        os.environ.update(COLAB_TUNNEL_MODE='quick',COLAB_AUTO_PAIR='1')
        self.g['check'].side_effect=[None,None, RuntimeError('Host authentication failed')]
        with self.assertRaises(RuntimeError):
            await self.setup()
        self.proc.terminate.assert_called_once()
        self.assertIsNone(self.s['tunnel_process'])

    async def test_eof(self):
        with patch('builtins.input',side_effect=EOFError):
            self.assertFalse(await self.setup(interactive=True))

    def test_digest(self):
        path=self.root/'tunnel'/'cloudflared'
        response=MagicMock()
        response.__enter__.return_value=response
        response.read.side_effect=[b'bad',b'']
        with patch('urllib.request.build_opener') as op:
            op.return_value.open.return_value=response
            with self.assertRaises(RuntimeError):
                self.g['ensure_cloudflared']()
            self.assertIn('github.com/cloudflare/cloudflared/releases/download/',str(op.return_value.open.call_args))
            self.assertNotIn('api.github.com',str(op.return_value.open.call_args))
            self.assertFalse(path.exists())

    async def test_expiry_and_absent_qr(self):
        self.s.update(public=NAMED,private_confirmed=True)
        secret=secrets.token_urlsafe()
        os.environ['COLAB_CLOUDFLARE_TUNNEL_TOKEN']=secret
        grants=[dict(api=2,base='base',source='source',hostGroupId=self.s['host'],
                     epoch='epoch',origin=NAMED,code=secrets.token_hex(32)) for _ in range(2)]
        self.g['quick_grant']=AsyncMock(side_effect=grants)
        tasks=[]
        self.g['asyncio']=MagicMock(to_thread=asyncio.to_thread,sleep=AsyncMock(),create_task=tasks.append)
        logs=io.StringIO()
        with patch.dict('sys.modules',{'qrcode':None}),patch('IPython.display.display') as display,contextlib.redirect_stdout(logs):
            await self.g['refresh_pairing']()
            await self.g['refresh_pairing']()
            view=display.return_value
            first=display.call_args_list[0].args[0].data
            second=display.call_args_list[1].args[0].data
            for card,grant in zip((first,second),grants):
                self.assertIn('QR غير متاح',card)
                self.assertIn('colabsuper://pair#',card)
                self.assertIn(grant['code'],card)
                self.assertEqual(card.count(grant['code']),1)
                for private in (secret,self.s['token']):
                    self.assertNotIn(private,card+logs.getvalue())
                self.assertNotIn(grant['code'],logs.getvalue())
            await tasks[0]
            self.assertEqual(view.update.call_count,1)
            await tasks[1]
            self.assertEqual(view.update.call_count,2)
            self.assertNotIn('href',view.update.call_args.args[0].data)

    async def test_real_http_headers_and_grant(self):
        from aiohttp.test_utils import TestClient,TestServer
        from backend.server import create_app
        from backend.contract import Contract
        token=self.s['token']
        app=create_app('fixture',token,providers={},probe=AsyncMock(return_value={}),strict=True)
        async with TestClient(TestServer(app)) as api:
            info=await (await api.get('/v1/hello',params={'api':'2','nonce':secrets.token_hex(16)})).json()
            auth=Contract('fixture',token,info['epoch']).bearer.decode()
            for origin in (QUICK,NAMED):
                host=urlsplit(origin).hostname
                headers={'Host':host,'X-Forwarded-Host':host,'X-Forwarded-Proto':'https','Authorization':auth}
                path='/v1/notebook/pair/issue'
                reply=await api.post(path,headers=headers,json={'origin':origin})
                self.assertEqual(reply.status,200)
                data=await reply.json()
                self.assertEqual((data['origin'],data['expiresIn']),(origin,60))
                self.assertNotIn(token,str(data))
                reply=await api.post(path,headers=dict(headers,Origin=origin),json={'origin':origin})
                self.assertEqual(reply.status,403)

    async def test_start_reader_failure(self):
        self.mock_start()
        os.environ['COLAB_TUNNEL_MODE']='quick'
        await asyncio.to_thread(lambda:None)
        with patch('threading.Thread.start',side_effect=RuntimeError),self.assertRaises(RuntimeError):
            await self.setup()
        self.proc.terminate.assert_called_once()
        self.assertIsNone(self.s['tunnel_process'])

    async def test_refresh_rejects_dead_process(self):
        self.previous(1)
        self.s['private_confirmed']=True
        with self.assertRaises(RuntimeError):
            await self.g['refresh_pairing']()
        self.assertIsNone(self.s['tunnel_process'])

    async def test_strict_quick(self):
        for bad in ('/','?a','#b',':443','.evil.org','@example.org','/extra','?','#'):
            self.assertFalse(self.g['_quick_url'](QUICK+bad))
        self.assertFalse(self.g['_quick_url']('https://user@demo.trycloudflare.com'))

    async def test_process_exits_during_check(self):
        self.mock_start()
        os.environ['COLAB_TUNNEL_MODE']='quick'
        async def check(origin,*args):
            if origin==QUICK:
                self.proc.poll.return_value=1
                await asyncio.sleep(5)
        self.g['check']=check
        with self.assertRaisesRegex(RuntimeError,'exited'):
            await asyncio.wait_for(self.setup(),1)
        self.assertIsNone(self.s['tunnel_process'])

    async def test_retry_limits(self):
        self.mock_start()
        os.environ['COLAB_TUNNEL_MODE']='quick'
        self.g['check'].side_effect=[None,RuntimeError('HTTP 502'),RuntimeError('HTTP 401')]
        with patch('asyncio.sleep',new=AsyncMock()),self.assertRaisesRegex(RuntimeError,'401'):
            await self.setup()
        self.assertEqual(self.g['check'].await_count,3)
        self.proc.terminate.assert_called_once()

    def test_cache_and_custom(self):
        import shutil
        self.g['shutil']=shutil
        data=b'local test file'
        custom=self.root/'local'
        custom.write_bytes(data)
        os.environ.update(COLAB_CLOUDFLARE_BIN=str(custom),COLAB_CLOUDFLARE_SHA256=hashlib.sha256(data).hexdigest())
        with patch('urllib.request.build_opener') as op:
            path=self.g['ensure_cloudflared']()
            self.assertEqual(path,self.root/'tunnel'/'cloudflared')
            self.assertEqual(self.g['ensure_cloudflared'](),path)
            path.write_bytes(b'corrupt')
            with self.assertRaisesRegex(RuntimeError,'SHA256'):self.g['ensure_cloudflared']()
            self.assertFalse(path.exists())
            op.assert_not_called()

    def test_download_redirect_restricted(self):
        from urllib.error import HTTPError
        for bad in ('http://github.com/x','https://github.com.evil.org/x','https://user@github.com/x'):
            with patch('urllib.request.build_opener') as op:
                op.return_value.open.side_effect=HTTPError('https://github.com',302,'',{'Location':bad},None)
                with self.assertRaisesRegex(RuntimeError,'redirect refused'):
                    self.g['ensure_cloudflared']()
                op.return_value.open.assert_called_once()

    async def test_real_child_pipe_and_shutdown(self):
        import shutil
        self.g['shutil']=shutil
        exe=self.root/'test-child'
        exe.write_text("#!/bin/sh\nprintf 'INF | "+QUICK+" |\\n' >&2\n"
                       "head -c 131072 /dev/zero\nprintf '\\n'\nexec sleep 20\n")
        os.environ.update(COLAB_TUNNEL_MODE='quick',COLAB_CLOUDFLARE_BIN=str(exe),
                          COLAB_CLOUDFLARE_SHA256=hashlib.sha256(exe.read_bytes()).hexdigest())
        try:
            self.assertFalse(await asyncio.wait_for(self.setup(),3))
            proc,reader=self.s['tunnel_process'],self.s['tunnel_thread']
            self.assertIsNone(proc.poll())
            self.assertEqual(self.s['tunnel_origin'],QUICK)
            os.environ['COLAB_TUNNEL_MODE']='off'
            await self.setup()
            self.assertIsNotNone(proc.poll())
            self.assertFalse(reader.is_alive())
            self.assertTrue(proc.stdout.closed)
        finally:
            self.g['stop_tunnel']()

    async def test_named_auto_private(self):
        self.mock_start()
        secret=secrets.token_urlsafe()
        os.environ.update(COLAB_AUTO_PAIR='1',COLAB_PAIRING_PRIVATE='1',COLAB_TUNNEL_MODE='named',
                          COLAB_PUBLIC_HTTPS_ORIGIN=NAMED,COLAB_CLOUDFLARE_TUNNEL_TOKEN=secret)
        self.proc.stdout=io.BytesIO((secret+' '+self.s['token']+' '+QUICK).encode())
        self.g['show_quick_pairing']=AsyncMock()
        logs=io.StringIO()
        with patch('builtins.input',side_effect=AssertionError),contextlib.redirect_stdout(logs):
            self.assertTrue(await self.setup())
            self.g['stop_tunnel']()
        for private in (secret,self.s['token'],QUICK):
            self.assertNotIn(private,logs.getvalue())
        self.g['show_quick_pairing'].assert_awaited_once()

    async def test_interactive_eof_and_kill(self):
        self.mock_start()
        os.environ.update(COLAB_TUNNEL_MODE='quick')
        with patch('builtins.input',side_effect=EOFError):
            self.assertFalse(await self.setup(interactive=True))
        self.assertIsNone(self.s['public'])
        self.proc.wait.side_effect=[subprocess.TimeoutExpired('child',5),0]
        self.g['stop']()
        self.proc.kill.assert_called_once()
        self.assertIsNone(self.s['process'])
        self.assertIsNone(self.s['tunnel_process'])

    async def test_quick_rejects_all_redirects(self):
        self.mock_start()
        os.environ.update(COLAB_TUNNEL_MODE='quick')
        self.g['check'].side_effect=[None,RuntimeError('HTTP 302')]
        with self.assertRaisesRegex(RuntimeError,'302'):
            await self.setup()
        self.assertEqual(self.g['check'].await_count,2)
        self.proc.terminate.assert_called_once()

    async def test_missing_secret(self):
        spawn=self.mock_start()
        os.environ.update(COLAB_TUNNEL_MODE='named',COLAB_PUBLIC_HTTPS_ORIGIN=NAMED)
        with patch.dict('sys.modules',{'kaggle_secrets':None}),self.assertRaisesRegex(RuntimeError,'Missing'):
            await self.setup()
        spawn.assert_not_called()

    async def test_cancel_start(self):
        self.mock_start()
        self.proc.stdout=io.BytesIO(b'')
        os.environ['COLAB_TUNNEL_MODE']='quick'
        task=asyncio.create_task(self.setup())
        await asyncio.sleep(.1)
        task.cancel()
        with self.assertRaises(asyncio.CancelledError):await task
        self.proc.terminate.assert_called_once()
        self.assertIsNone(self.s['tunnel_process'])

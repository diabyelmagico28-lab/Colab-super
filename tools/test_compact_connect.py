import ast
import asyncio
import base64
import json
import os
import time
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock, patch
from urllib.parse import urlsplit
from backend.contract import BASE, source_hash


class Connect(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.view = self.enterContext(patch('IPython.display.display'))
        proc = MagicMock()
        proc.poll.return_value = None
        self.state = dict(public=None, process=proc, epoch='e', host='test',
                          token='fixture', pairing_render_id=0)
        def require(ok, msg):
            if not ok:
                raise RuntimeError(msg)
        self.ns = dict(os=os, asyncio=asyncio, S=self.state, cs_runtime=self.state,
                       time=time, require=require, check=AsyncMock(), base64=base64,
                       urlsplit=urlsplit, local='http://localhost', _ensure_qr=MagicMock())
        src = Path('tools/notebooks/public.py.txt').read_text()
        exec(src.rsplit('await setup_public()', 1)[0], self.ns)
        self.ns['quick_grant'] = AsyncMock(return_value=dict(
            api=3, base=BASE, source=source_hash(), hostGroupId='test',
            epoch='e', origin='https://lab.example', code='a'*64, expiresIn=300))
        doc = json.loads(Path('notebooks/ColabSuper_Compact.ipynb').read_text())
        self.code = ''.join(doc['cells'][2]['source'])

    async def run_pair(self, *answers):
        with patch('builtins.input', side_effect=answers):
            await eval(compile(self.code, 'connect', 'exec', ast.PyCF_ALLOW_TOP_LEVEL_AWAIT), self.ns)

    async def test_first_pair_then_refresh(self):
        await self.run_pair('https://lab.example', 'lab.example')
        self.assertEqual(self.state['public'], 'https://lab.example')
        self.assertEqual(self.ns['check'].await_count, 2)
        html = self.view.call_args.args[0].data
        self.assertIn('colabsuper://pair#', html)
        self.assertIn('data:image/png;base64,iVBOR', html)
        await self.run_pair()
        self.assertEqual(self.ns['quick_grant'].await_count, 2)

    async def test_unconfirmed(self):
        await self.run_pair('https://lab.example', 'no')
        self.ns['check'].assert_not_awaited()
        self.ns['quick_grant'].assert_not_awaited()

    async def test_no_gateway(self):
        await self.run_pair('')
        self.ns['quick_grant'].assert_not_awaited()
        self.assertIsNone(self.state['public'])

    async def test_identity_changed(self):
        self.ns['check'].side_effect = [None, RuntimeError('Runtime changed')]
        with self.assertRaisesRegex(RuntimeError, 'Runtime changed'):
            await self.run_pair('https://lab.example', 'lab.example')
        self.assertIsNone(self.state['public'])
        self.ns['quick_grant'].assert_not_awaited()

    async def test_reject_secret_in_url(self):
        with self.assertRaises(RuntimeError):
            await self.run_pair('https://user:secret@lab.example')
        self.ns['check'].assert_not_awaited()

    async def launch_choice(self, provider='cloudflared', hosted=False):
        from tools.test_compact_notebooks import CompactTests
        raw = CompactTests().source('Colab')
        self.assertIn('tunnel_provider = "cloudflared"', raw)
        if provider != 'cloudflared':
            raw = raw.replace('tunnel_provider = "cloudflared"', f'tunnel_provider = "{provider}"', 1)
        if hosted:
            os.environ['COLAB_RELEASE_TAG'] = 'fixture'
        config = {}
        async def capture(code, ns):
            config.update(os.environ)
        self.ns['eval'] = capture
        with patch('shutil.which', return_value='/gpu'), patch(
            'urllib.request.build_opener',return_value=CompactTests().blob('ColabSuper_Launcher.ipynb')
        ),patch('importlib.util.find_spec',return_value=True):
            await eval(compile(raw, 'start', 'exec', ast.PyCF_ALLOW_TOP_LEVEL_AWAIT), self.ns)
        return config

    async def test_default_cloudflared_quick(self):
        env=await self.launch_choice(provider='cloudflared', hosted=False)
        self.assertEqual(env['COLAB_TUNNEL_MODE'], 'quick')
        self.assertEqual(env['COLAB_AUTO_PAIR'], '1')
        self.assertEqual(env['COLAB_PAIRING_PRIVATE'], '1')
        self.assertEqual(env['COLAB_KEEP_ALIVE'], '1')
        self.assertNotIn('COLAB_PUBLIC_HTTPS_ORIGIN',env)

    async def test_hosted_colab_starts_quick_without_refusal(self):
        env=await self.launch_choice(provider='cloudflared', hosted=True)
        self.assertEqual(env['COLAB_TUNNEL_MODE'], 'quick')
        self.assertEqual(env['COLAB_AUTO_PAIR'], '1')

    async def test_explicit_off_keeps_local(self):
        self.assertEqual((await self.launch_choice(provider='off'))['COLAB_TUNNEL_MODE'], 'off')

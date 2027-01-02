import ast
import base64
import html
import json
from pathlib import Path
import re
import shutil
import unittest
from unittest.mock import patch
from urllib.parse import urlsplit, parse_qsl
import aiohttp
from tools.kaggle_cpu import build

class CPUNotebook(unittest.IsolatedAsyncioTestCase):
    async def test_pair_only(self):
        data = Path('notebooks/KaggleSuper_CPU.ipynb').read_text()
        self.assertEqual(build(), data)
        cells = json.loads(data)['cells']
        ns = dict(bundle=base64.b64encode(Path('notebooks/backend-bundle.zlib').read_bytes()).decode())
        exec(''.join(cells[1]['source']),ns)
        self.assertFalse(ns['enable_model'] or ns['pair_phone'])
        code = compile(''.join(cells[2]['source']), 'cpu', 'exec', ast.PyCF_ALLOW_TOP_LEVEL_AWAIT)
        try:
            await eval(code,ns)
            s = ns['S']
            proc = s['process']
            await eval(code,ns)
            self.assertIs(proc,s['process'])
            with patch.dict('os.environ',KAGGLE_KERNEL_RUN_TYPE='Batch'):
                ns['pair_phone']=True
                with self.assertRaises(RuntimeError):
                    await ns['start_cpu']()
                ns['pair_phone']=False
            self.assertFalse((s['root']/'engine.json').exists())
            self.assertIsNone(s.get('tunnel_process'))
            self.assertEqual(ns['detect'](),{})
            with self.assertRaises(RuntimeError):
                await ns['cpu_chat']('test')
            # Only the external origin is simulated. Exercise actual server grants.
            s.update(public='https://example.org',private_confirmed=True)
            with patch('IPython.display.display') as display:
                await ns['show_quick_pairing'](verified=True)
            card = display.call_args.args[0].data
            self.assertNotIn(s['token'],card)
            href = html.unescape(re.search('href="([^"]+)"',card)[1])
            self.assertTrue(href.startswith('colabsuper://pair#'))
            png = base64.b64decode(re.search('data:image/png;base64,([^"]+)',card)[1])
            self.assertTrue(png.startswith(b'\x89PNG'))
            grant = dict(parse_qsl(urlsplit(href).fragment))
            grant['api'] = int(grant['api'])
            async with aiohttp.ClientSession() as client:
                for status in (200,410):
                    async with client.post(ns['local']+'/v1/notebook/pair/redeem',json=grant) as res:
                        self.assertEqual(res.status,status)
            ns['enable_model']=True
            with self.assertRaises(RuntimeError):
                await ns['start_cpu']()
            self.assertIsNone(proc.poll())
        finally:
            if 'stop' in ns:
                ns['stop']()
            if 'S' in ns:
                shutil.rmtree(ns['S']['root'])

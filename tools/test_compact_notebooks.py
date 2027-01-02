import ast
import asyncio
import base64
import builtins
import hashlib
import io
import json
import os
import re
from pathlib import Path
from unittest import IsolatedAsyncioTestCase
from unittest.mock import AsyncMock, MagicMock, patch
from urllib.parse import parse_qs, urlsplit

from tools.compact_notebooks import generate


class CompactTests(IsolatedAsyncioTestCase):
    def setUp(self):
        self.ns = {}
        self.env = self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.display = self.enterContext(patch('IPython.display.display'))
        self.gpu = self.enterContext(patch('shutil.which', return_value='/fixture/nvidia-smi'))

    def source(self, platform, index=1):
        return ''.join(json.loads(Path(f'notebooks/{platform}Super_Compact.ipynb').read_bytes())['cells'][index]['source'])

    async def run_cell(self, platform, index=1):
        r = eval(compile(self.source(platform,index), 'compact', 'exec', ast.PyCF_ALLOW_TOP_LEVEL_AWAIT),self.ns)
        if r is not None: await r

    def blob(self, name, tamper=False):
        original = Path('notebooks',name).read_bytes()
        sha=hashlib.sha1(f'blob {len(original)}\0'.encode()+original).hexdigest()
        data=(b'x'+original[1:]) if tamper else original
        response=MagicMock();response.__enter__.return_value=response
        response.geturl.return_value='https://api.github.com/repos/diabyelmagico28-lab/Colab-super/git/blobs/'+sha
        response.read.return_value=json.dumps(dict(sha=sha,size=len(original),encoding='base64',content=base64.b64encode(data).decode())).encode()
        opener=MagicMock();opener.open.return_value=response
        return opener

    def test_regeneration_and_no_saved_output(self):
        import nbformat
        generate(True)
        for platform in ('Kaggle','Colab'):
            doc=nbformat.read(f'notebooks/{platform}Super_Compact.ipynb',4);nbformat.validate(doc)
            cells=[c for c in doc.cells if c.cell_type=='code']
            self.assertEqual(len(cells),4 if platform=='Colab' else 3)
            self.assertLess(len(cells[0].source.splitlines()),75)
            if platform=='Colab':
                self.assertEqual([line.split('=')[0].strip() for line in cells[0].source.splitlines() if '#@param' in line], ['prepare_models','tunnel_provider','keep_alive','private_permitted_gateway'])
            for c in cells:self.assertEqual(c.outputs,[]);self.assertIsNone(c.execution_count)

    async def test_batch_and_missing_gpu_do_not_fetch_or_start(self):
        with patch('urllib.request.build_opener') as opener:
            self.env['KAGGLE_KERNEL_RUN_TYPE']='Batch';await self.run_cell('Kaggle');opener.assert_not_called()
            self.env['KAGGLE_KERNEL_RUN_TYPE']='Interactive';self.gpu.return_value=None
            await self.run_cell('Kaggle');await self.run_cell('Colab');opener.assert_not_called()
        self.assertNotIn('COLAB_TUNNEL_MODE',self.env)

    async def test_tampered_source_rejected_before_exec(self):
        self.env['KAGGLE_KERNEL_RUN_TYPE']='Interactive'
        with patch('urllib.request.build_opener',return_value=self.blob('ColabSuper_Lite.ipynb',tamper=True)):
            with self.assertRaisesRegex(RuntimeError,'بصمة'):
                await self.run_cell('Kaggle')
        self.assertNotIn('_lite_start',self.ns)

    async def test_kaggle_direct_start_and_renew_no_widget(self):
        self.env['KAGGLE_KERNEL_RUN_TYPE']='Interactive'
        def definitions(code, ns):
            builtins.exec(code,ns)
            ns['_lite_qr']=MagicMock();ns['_lite_boot']=AsyncMock()
        self.ns['exec']=definitions
        with patch('urllib.request.build_opener',return_value=self.blob('ColabSuper_Lite.ipynb')):
            await self.run_cell('Kaggle')
        self.ns['_lite_boot'].assert_awaited_once();self.assertNotIn('_lite_button',self.ns)
        self.assertEqual(self.env['COLAB_PAIRING_PRIVATE'],'1')
        self.ns['cs_runtime']={'public':'https://fixture.invalid'};self.ns['refresh_pairing']=AsyncMock();self.ns['stop']=MagicMock()
        await self.run_cell('Kaggle');await self.run_cell('Kaggle',2)
        self.assertEqual(self.ns['refresh_pairing'].await_count,2)
        self.ns['_lite_boot'].assert_awaited_once()
        await self.run_cell('Kaggle',3);self.ns['stop'].assert_called_once();self.assertNotIn('COLAB_PAIRING_PRIVATE',self.env)

    async def test_kaggle_engine_opt_in_reaches_verified_lite_boot(self):
        self.env['KAGGLE_KERNEL_RUN_TYPE']='Interactive'
        def definitions(code, ns):
            builtins.exec(code,ns)
            ns['_lite_qr']=MagicMock();ns['_lite_boot']=AsyncMock()
        self.ns['exec']=definitions
        source=self.source('Kaggle').replace('prepare_models = False\n','prepare_models = True\n',1)
        with patch('urllib.request.build_opener',return_value=self.blob('ColabSuper_Lite.ipynb')):
            await eval(compile(source,'kaggle-model-opt-in','exec',ast.PyCF_ALLOW_TOP_LEVEL_AWAIT),self.ns)
        self.assertIn('prepare_models = True',self.ns['code'])
        self.assertNotIn('prepare_models = False #@param',self.ns['code'])
        self.ns['_lite_boot'].assert_awaited_once()

    async def test_colab_off_mode_never_starts_tunnel_even_stale_env(self):
        self.env.update(COLAB_TUNNEL_MODE='quick',COLAB_AUTO_PAIR='1',COLAB_PUBLIC_HTTPS_ORIGIN='https://fixture.invalid',COLAB_PAIRING_PRIVATE='1')
        async def launch():
            self.assertEqual(self.env['COLAB_TUNNEL_MODE'],'off')
            self.assertEqual(self.env['COLAB_AUTO_PAIR'],'0')
            self.assertEqual(self.env['COLAB_PAIRING_PRIVATE'],'0')
            self.assertNotIn('COLAB_PUBLIC_HTTPS_ORIGIN',self.env)
        self.ns['eval']=lambda code,ns:launch()
        self.ns['cs_runtime']={'public':'https://old.invalid','private_confirmed':True}
        source=self.source('Colab').replace('tunnel_provider = "cloudflared"','tunnel_provider = "off"',1)
        with patch('urllib.request.build_opener',return_value=self.blob('ColabSuper_Launcher.ipynb')):
            await eval(compile(source,'colab-off','exec',ast.PyCF_ALLOW_TOP_LEVEL_AWAIT),self.ns)
        self.assertIsNone(self.ns['cs_runtime']['public'])
        await self.run_cell('Colab',3)
        self.assertEqual(self.env['COLAB_TUNNEL_MODE'],'quick') # restore caller configuration only

    async def test_colab_compact_chat_requires_approval_and_uses_verified_helper(self):
        self.ns['_read_launcher']=MagicMock(return_value="async def notebook_model_chat(model_id,prompt,*,approved=False):\n    calls.append((model_id,prompt,approved))\n\nmodel_id = 'unused'\n")
        self.ns['calls']=[]; self.ns['S']={'epoch':'fixture'}
        await self.run_cell('Colab',4)
        self.ns['_read_launcher'].assert_not_called()
        source=self.source('Colab',4).replace('approve_model_and_chat = False','approve_model_and_chat = True').replace("prompt = ''", "prompt = 'hello'")
        await eval(compile(source,'compact-chat','exec',ast.PyCF_ALLOW_TOP_LEVEL_AWAIT),self.ns)
        self.ns['_read_launcher'].assert_called_once_with(11)
        self.assertEqual(self.ns['calls'], [('qwen2-5-coder-0-5b','hello',True)])

    async def test_pairing_html_and_real_png_same_grant(self):
        from PIL import Image
        import qrcode
        from backend.contract import BASE,source_hash
        source=Path('tools/notebooks/public.py.txt').read_text()
        tree=ast.parse(source)
        tree.body=[n for n in tree.body if isinstance(n,(ast.FunctionDef,ast.AsyncFunctionDef))]
        state={'public':'https://fixture.invalid','epoch':'fixture-epoch','host':'fixture','private_confirmed':True,'process':MagicMock()}
        state['process'].poll.return_value=None;state['token']='fixture-secret-not-for-display'
        def require(ok,msg):
            if not ok:raise RuntimeError(msg)
        grant=dict(api=3,base=BASE,source=source_hash(),hostGroupId='fixture',epoch='fixture-epoch',origin=state['public'],code='a'*64,expiresIn=300)
        import time
        ns=dict(S=state,commit=BASE,source=source_hash(),check=AsyncMock(),asyncio=asyncio,require=require,time=time,os=os,base64=base64)
        exec(compile(tree,'public','exec'),ns);ns['quick_grant']=AsyncMock(return_value=grant)
        orig=ns['pairing_qr'];encoded=[]
        def record(href,encoder):encoded.append(href);return orig(href,encoder)
        ns['pairing_qr']=record
        tasks=[]
        def capture(c):tasks.append(c);c.close()
        with patch('asyncio.create_task',side_effect=capture):await ns['show_quick_pairing'](verified=True)
        html=self.display.call_args.args[0].data
        self.assertIn('اتصل بالتطبيق',html);self.assertNotIn(state['token'],html)
        import html as h
        uri=h.unescape(re.search(r'href="([^"]+)"',html).group(1))
        self.assertEqual(uri,encoded[0]);self.assertEqual(parse_qs(urlsplit(uri).fragment)['code'],['a'*64])
        png=base64.b64decode(re.search(r'data:image/png;base64,([^\"]+)',html).group(1),validate=True)
        with Image.open(io.BytesIO(png)) as pic:
            self.assertEqual(pic.format,'PNG');self.assertGreater(pic.width,200);pic.verify()
        self.assertEqual(len(tasks),1)

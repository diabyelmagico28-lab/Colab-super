"""Regression for failures reproduced on a real Google Colab T4."""
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from backend import model_engine_setup as setup
from backend.hub import _model_response, _trusted_model_url


class EngineEnvironment(unittest.TestCase):
    def test_cuda_prepare_keeps_original_driver_library_paths(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {
            'PATH': '/usr/bin', 'HOME': tmp,
            'LD_LIBRARY_PATH': '/usr/local/nvidia/lib64::/usr/lib64-nvidia:/usr/local/nvidia/lib64',
        }, clear=True):
            root = Path(tmp)
            def unpack(_archive, dest):
                dest.mkdir()
                (dest/'libtest.so').write_bytes(b'library')
                if dest.name == 'part-0':
                    (dest/'llama-server').write_bytes(b'binary')

            def download(_asset, stage):
                file = stage/'mock-archive'; file.touch(); return file

            observed = []
            def execute(args, **kwargs):
                result = MagicMock()
                if args[0] == 'nvidia-smi':
                    result.stdout = '535.1\n'
                else:
                    observed.append(kwargs['env']['LD_LIBRARY_PATH'])
                    result.stdout = b'build: 13876'; result.stderr = b''
                return result

            # This is a Colab/Linux x86_64 fixture, not an attempt to
            # install CUDA on the macOS CI host. Keep the real platform guard.
            with patch.object(setup.platform, 'system', return_value='Linux'), \
                 patch.object(setup.platform, 'machine', return_value='x86_64'), \
                 patch.object(setup, '_download', side_effect=download), \
                 patch.object(setup, '_verified'), patch.object(setup, '_unpack', side_effect=unpack), \
                 patch.object(setup.shutil, 'disk_usage', return_value=MagicMock(free=10**11)), \
                 patch.object(setup.subprocess, 'run', side_effect=execute):
                params = setup.prepare(root/'engine', mode='cuda')
            paths = params['LD_LIBRARY_PATH'].split(':')
            self.assertEqual(paths[:2], ['/usr/local/nvidia/lib64', '/usr/lib64-nvidia'])
            self.assertEqual(len(paths), 4)
            self.assertTrue(all(Path(p).is_absolute() for p in paths))
            self.assertEqual(observed, [params['LD_LIBRARY_PATH']])


    def test_cuda_prepare_rejects_unsupported_host_before_execution(self):
        with patch.object(setup.platform, 'system', return_value='Darwin'), \
             patch.object(setup.platform, 'machine', return_value='arm64'), \
             patch.object(setup.subprocess, 'run') as run:
            with self.assertRaisesRegex(ValueError, 'unsupported_engine_platform'):
                setup.prepare(Path('/fixture/engine'), mode='cuda')
            run.assert_not_called()


class GoogleCdn(unittest.IsolatedAsyncioTestCase):
    async def test_official_gcp_redirect_accepted_but_lookalikes_rejected(self):
        client = MagicMock()
        redirect, final = MagicMock(), MagicMock()
        redirect.status = 302
        target = 'https://us.gcp.cdn.hf.co/asset?signature=fixture'
        redirect.headers = {'Location': target}
        final.status = 206
        client.get.side_effect = [redirect, final]
        redirect.__aenter__.return_value = redirect
        final.__aenter__.return_value = final
        # MagicMock supplies async __aenter__ and __aexit__.
        async with _model_response(client, 'https://huggingface.co/Qwen/model/resolve/rev/model.gguf', {}, 5) as response:
            self.assertIs(response, final)
        self.assertEqual(client.get.call_count, 2)
        self.assertEqual(client.get.call_args.args[0], target)
        self.assertFalse(client.get.call_args.kwargs['allow_redirects'])
        for bad in ('http://us.gcp.cdn.hf.co/a', 'https://us.gcp.cdn.hf.co.evil.invalid/a',
                    'https://secret@us.gcp.cdn.hf.co/a', 'https://us.gcp.cdn.hf.co:444/a'):
            with self.subTest(url=bad):
                self.assertFalse(_trusted_model_url(bad))

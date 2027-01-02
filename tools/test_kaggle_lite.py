import ast
import os
from pathlib import Path
from unittest import IsolatedAsyncioTestCase
from unittest.mock import AsyncMock, MagicMock, patch

import nbformat


class Lite(IsolatedAsyncioTestCase):
    def setUp(self):
        self.cells = nbformat.read(Path("notebooks/ColabSuper_Lite.ipynb"), 4).cells
        self.env = self.enterContext(patch.dict(os.environ, {"KAGGLE_KERNEL_RUN_TYPE": "Interactive"}, clear=True))
        self.display = self.enterContext(patch("IPython.display.display"))
        self.ns = {}

    async def run_cell(self, index):
        result = eval(compile(self.cells[index].source, "lite", "exec", ast.PyCF_ALLOW_TOP_LEVEL_AWAIT), self.ns)
        if result is not None:
            await result

    def test_three_clean_cells(self):
        self.assertEqual(len(self.cells), 3)
        for cell in self.cells:
            self.assertTrue(cell.metadata.jupyter.source_hidden)
            self.assertEqual(cell.cell_type, "code")
            self.assertFalse(cell.outputs)
            self.assertIsNone(cell.execution_count)
        self.assertIn("source_check()", self.cells[0].source)
        self.assertIn("grant['expiresIn']==300", self.cells[0].source)

    async def test_batch_never_exposes_grant(self):
        self.env["KAGGLE_KERNEL_RUN_TYPE"] = "Batch"
        with patch("subprocess.Popen") as proc:
            await self.run_cell(0)
            proc.assert_not_called()
        self.assertNotIn("COLAB_PAIRING_PRIVATE", self.env)

    async def test_private_click_and_refresh_stop(self):
        with patch("subprocess.Popen") as proc:
            await self.run_cell(0)
            proc.assert_not_called()
        self.assertNotIn("COLAB_PAIRING_PRIVATE", self.env)
        self.ns["_lite_boot"] = AsyncMock()
        self.ns["_lite_qr"] = MagicMock()
        await self.ns["_lite_start"]()
        self.ns["_lite_boot"].assert_awaited_once()
        self.assertEqual(self.env["COLAB_TUNNEL_MODE"], "quick")
        self.assertEqual(self.env["COLAB_AUTO_PAIR"], "1")
        self.assertEqual(self.env["COLAB_PAIRING_PRIVATE"], "1")
        self.ns["cs_runtime"] = {"public": "https://fixture.invalid"}
        self.ns["refresh_pairing"] = AsyncMock()
        self.ns["stop"] = MagicMock()
        await self.run_cell(1)
        self.ns["refresh_pairing"].assert_awaited_once()
        await self.run_cell(2)
        self.ns["stop"].assert_called_once()
        self.assertNotIn("COLAB_PAIRING_PRIVATE", self.env)

    async def test_out_of_order(self):
        await self.run_cell(1)
        await self.run_cell(2)
        self.assertNotIn("COLAB_PAIRING_PRIVATE", self.env)

    async def test_actual_boot_with_local_server(self):
        import asyncio, base64, json, socket, tempfile, urllib.request
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as folder:
            probe = Path(folder)/"nvidia-smi"
            probe.write_text("#!/bin/sh\necho '0, GPU-0, Test, 15360, 12000'\n")
            probe.chmod(0o700)
            os.environ['PATH'] = folder + ':/usr/bin:/bin'
            with socket.socket() as sock:
                sock.bind(('127.0.0.1',0))
                port=sock.getsockname()[1]
            self.cells[0].source=self.cells[0].source.replace("port = 8787",f"port = {port}")
            packed=Path("notebooks/backend-bundle.zlib").read_bytes()
            opener=MagicMock()
            def fetch(request, **kwargs):
                response=MagicMock()
                response.__enter__.return_value=response
                response.geturl.return_value=request.full_url
                response.status=200
                response.read.return_value=json.dumps(dict(sha=request.full_url.split('/')[-1],
                    size=len(packed),encoding='base64',content=base64.b64encode(packed).decode())).encode()
                return response
            opener.open.side_effect=fetch
            await self.run_cell(0)
            try:
                with patch.object(urllib.request,'build_opener',return_value=opener):
                    await self.ns['_lite_boot']()
                state=self.ns['cs_runtime']
                self.assertTrue(state['epoch'])
                self.assertIsNone(state['process'].poll())
                self.assertIsNone(state['tunnel_process'])
                self.assertIsNone(state['public'])
            finally:
                self.ns['_lite_stop']()
                import shutil
                shutil.rmtree(self.ns['cs_runtime']['root'])

    async def test_button_starts_once_and_stop_prevents_late_click(self):
        await self.run_cell(0)
        self.ns["_lite_boot"] = AsyncMock()
        self.ns["_lite_qr"] = MagicMock()
        button = self.ns["_lite_button"]
        button.click()
        button.click()
        await self.ns["_lite_task"]
        self.ns["_lite_boot"].assert_awaited_once()
        await self.run_cell(2)
        await self.run_cell(0)
        button = self.ns["_lite_button"]
        await self.run_cell(2)
        button.click()
        self.assertTrue(button.disabled)
        self.assertNotIn("COLAB_PAIRING_PRIVATE", self.env)

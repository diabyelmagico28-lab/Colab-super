"""Independent checks of notebook pairing display (mock transport; no network)."""
import ast
import asyncio
import contextlib
import io
from pathlib import Path
import unittest
from unittest.mock import AsyncMock, MagicMock, patch
from urllib.parse import urlsplit

from backend.contract import BASE, source_hash


class NotebookPairingTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        source = Path("tools/notebooks/public.py.txt").read_text()
        tree = ast.parse(source)
        tree.body = [node for node in tree.body if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))]
        process = MagicMock()
        process.poll.return_value = None
        self.state = {"public": "https://fixture.invalid", "epoch": "fixture-epoch",
                      "process": process, "token": "example-fixture-" * 3, "host": "fixture"}
        self.check = AsyncMock()
        self.sleep = AsyncMock()
        self.ns = {
            "S": self.state, "commit": BASE, "source": source_hash(),
            "check": self.check, "urlsplit": urlsplit, "asyncio": MagicMock(sleep=self.sleep),
            "local": "http://127.0.0.1:8787", "require": self.require,
        }
        exec(compile(tree, "public.py.txt", "exec"), self.ns)

    @staticmethod
    def require(ok, message):
        if not ok:
            raise RuntimeError(message)

    def test_pairing_payload_exact_and_stale_process_rejected(self):
        self.assertEqual(self.ns["pairing_code"]().split("|"), [
            "COLABSUPER1", BASE, source_hash(), self.state["public"], self.state["token"],
        ])
        self.state["process"].poll.return_value = 1
        with self.assertRaises(RuntimeError):
            self.ns["pairing_code"]()

    async def test_declined_private_confirmation_never_displays_secret(self):
        with patch("builtins.input", return_value=""), contextlib.redirect_stdout(io.StringIO()) as output:
            await self.ns["show_pairing"]()
        self.assertNotIn(self.state["token"], output.getvalue())
        self.check.assert_not_awaited()

    async def test_private_confirmation_rechecks_identity_and_clears_output(self):
        with patch("builtins.input", return_value="PRIVATE"), patch("IPython.display.clear_output") as clear, contextlib.redirect_stdout(io.StringIO()) as output:
            await self.ns["show_pairing"]()
        self.check.assert_awaited_once_with(self.state["public"], self.state["token"], self.state["epoch"])
        self.assertIn(self.ns["pairing_code"](), output.getvalue())
        self.sleep.assert_awaited_once_with(45)
        clear.assert_called_once_with(wait=False)

    async def test_failed_identity_check_never_displays_secret(self):
        self.check.side_effect = RuntimeError("wrong server")
        with patch("builtins.input", return_value="PRIVATE"), contextlib.redirect_stdout(io.StringIO()) as output:
            with self.assertRaises(RuntimeError):
                await self.ns["show_pairing"]()
        self.assertNotIn(self.state["token"], output.getvalue())

    async def test_interrupt_clears_output(self):
        self.sleep.side_effect = asyncio.CancelledError
        with patch("builtins.input", return_value="PRIVATE"), patch("IPython.display.clear_output") as clear, contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(asyncio.CancelledError):
                await self.ns["show_pairing"]()
        clear.assert_called_once_with(wait=False)

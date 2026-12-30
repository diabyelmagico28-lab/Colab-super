import os
from pathlib import Path
import unittest
from unittest.mock import patch


class NotebookProviders(unittest.TestCase):
    def test_server_credentials_are_optional_and_scoped(self):
        src = Path("tools/notebooks/run.py.txt").read_text()
        ns = {"os": os, "PLATFORM": "Colab"}
        code = compile(src.split("async def launch()")[0], "<launcher>", "exec")
        exec(code, ns)
        opts = {
            "GEMINI_API_KEY": "fake",
            "GEMINI_MODEL": "test",
            "OPENROUTER_API_KEY": "unused",
            "COLAB_ALLOW_GENERATION": "1",
        }
        with patch.dict(os.environ, opts, clear=True):
            self.assertEqual(ns["provider_env"](), {})
            os.environ["COLAB_PROVIDERS"] = "gemini"
            self.assertEqual(
                ns["provider_env"](),
                {"GEMINI_MODEL": "test", "GEMINI_API_KEY": "fake", "COLAB_ALLOW_GENERATION": "1"},
            )
            del os.environ["COLAB_ALLOW_GENERATION"]
            self.assertNotIn("COLAB_ALLOW_GENERATION", ns["provider_env"]())
            os.environ["COLAB_PROVIDERS"] = "unsupported"
            with self.assertRaises(RuntimeError):
                ns["provider_env"]()

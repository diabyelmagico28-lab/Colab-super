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

    def test_invalid_optional_notices_do_not_block_launcher(self):
        src=Path("tools/notebooks/run.py.txt").read_text()
        ns={"os":os,"PLATFORM":"Colab"}
        exec(compile(src.split("async def launch()")[0],"<launcher>","exec"),ns)
        with patch.dict(os.environ,{},clear=True):
            self.assertEqual(ns["notice_env"](),{})
            os.environ["COLAB_NTFY_ENABLED"]="typo"
            self.assertEqual(ns["notice_env"](),{"COLAB_NTFY_ENABLED":"invalid"})
            os.environ["COLAB_NTFY_ENABLED"]="1"
            os.environ["COLAB_NTFY_URL"]="https://notice.fixture.invalid/short"
            with patch.dict("sys.modules",{"google.colab":None}):
                config=ns["notice_env"]()
            self.assertEqual(config["COLAB_NTFY_TOKEN"],"")
            self.assertEqual(config["COLAB_NTFY_ENABLED"],"1")

import os
from pathlib import Path
import socket
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch, AsyncMock
from types import SimpleNamespace

from aiohttp import web
from backend import advanced_browser as ab, browser_pipe as pipe
from backend.remote_reader import RemoteReader


class Selection(unittest.TestCase):
    def setUp(self):
        self.home = self.enterContext(tempfile.TemporaryDirectory())
        # Exercise the Linux launcher selection on every CI host.
        self.enterContext(patch.object(ab.sys, "platform", "linux"))
        self.enterContext(patch.object(os, "geteuid", return_value=1001, create=True))
        self.enterContext(patch.object(os, "access", return_value=True))
        self.enterContext(patch.object(Path, "is_file", return_value=True))

    def test_service_no_caller_arguments(self):
        with patch.object(pipe, "configured", return_value=True), patch(
            "shutil.which", return_value=None
        ):
            script = Path(
                ab.isolated_launcher(self.home, "/opt/google/chrome/chrome")
            ).read_text()
            self.assertIn("browser_pipe.py", script)
            self.assertNotIn("$@", script)
            self.assertNotIn("sudo", script)

    def test_no_service_preserves_isolation(self):
        with patch.object(pipe, "configured", return_value=False), patch(
            "shutil.which", return_value="/usr/bin/bwrap"
        ):
            script = Path(
                ab.isolated_launcher(self.home, "/usr/bin/chrome")
            ).read_text()
            for arg in [
                "--unshare-net",
                "--unshare-pid",
                "--unshare-ipc",
                "--unshare-uts",
                "--die-with-parent",
                "--ro-bind",
            ]:
                self.assertIn(arg, script)

    def test_untrusted_service_never_retries(self):
        with patch.object(pipe, "configured", side_effect=PermissionError), patch(
            "shutil.which", return_value="/usr/bin/bwrap"
        ):
            with self.assertRaises(ab.IsolationUnavailable):
                ab.isolated_launcher(self.home, "/opt/google/chrome/chrome")
        self.assertFalse(list(Path(self.home).iterdir()))

    def test_missing_mechanisms_and_root(self):
        with patch.object(pipe, "configured", return_value=False), patch(
            "shutil.which", return_value=None
        ):
            with self.assertRaises(ab.IsolationUnavailable):
                ab.isolated_launcher(self.home, "/usr/bin/chrome")
        with patch.object(os, "geteuid", return_value=0), patch.object(
            pipe, "configured", return_value=True
        ):
            with self.assertRaises(ab.IsolationUnavailable):
                ab.isolated_launcher(self.home, "/opt/google/chrome/chrome")

    def test_non_linux_rejects_before_service_or_fallback(self):
        for platform in ("darwin", "win32"):
            with self.subTest(platform=platform), patch.object(
                ab.sys, "platform", platform
            ), patch.object(pipe, "configured", return_value=True) as configured, patch(
                "shutil.which", return_value="/usr/bin/bwrap"
            ) as which:
                with self.assertRaisesRegex(
                    ab.IsolationUnavailable, "Non-root Linux with Chrome required"
                ):
                    ab.isolated_launcher(self.home, "/opt/google/chrome/chrome")
                configured.assert_not_called()
                which.assert_not_called()
                self.assertFalse(list(Path(self.home).iterdir()))

    def test_reject_wrong_owner_type_mode(self):
        for uid, mode in [(1, 0o140660), (0, 0o100660), (0, 0o140666)]:
            with patch.object(
                os, "lstat", return_value=SimpleNamespace(st_mode=mode, st_uid=uid)
            ):
                with self.assertRaises(PermissionError):
                    pipe.configured()


class Cleanup(unittest.IsolatedAsyncioTestCase):
    def test_disconnected_client_closes_service(self):
        peer, other = socket.socketpair()
        r, w = os.pipe()
        a, b = os.pipe()
        try:
            thread = threading.Thread(target=pipe.relay, args=(peer, r, b), daemon=True)
            thread.start()
            other.settimeout(2)
            os.write(w, b"one")
            self.assertEqual(other.recv(3), b"one")
            os.close(w)
            w = None
            thread.join(2)
            self.assertFalse(thread.is_alive())
            self.assertEqual(other.recv(3), b"")
        finally:
            peer.close()
            other.close()
            for fd in (r, w, a, b):
                if fd is not None:
                    os.close(fd)

    async def test_reader_cleanup(self):
        reader = RemoteReader(SimpleNamespace(epoch="e"))
        cfg = {
            k: "public.example"
            for k in [
                "COLAB_BROWSER_USE_HOSTS",
                "COLAB_BROWSER_USE_LIVE_HOSTS",
                "COLAB_BROWSER_USE_DYNAMIC_HOSTS",
            ]
        }
        cfg.update(
            COLAB_BROWSER_USE_LIVE_PYTHON=sys.executable,
            COLAB_BROWSER_USE_CHROME=sys.executable,
        )
        with patch.dict(os.environ, cfg), patch.object(
            ab, "worker", AsyncMock(side_effect=ab.IsolationUnavailable)
        ):
            with self.assertRaises(web.HTTPServiceUnavailable) as cm:
                await reader.call(
                    dict(
                        profile="browser-chat",
                        action="live",
                        epoch="e",
                        step="a" * 32,
                        url="https://public.example/a",
                        vision=False,
                    )
                )
        self.assertIn("BROWSER_ISOLATION_UNAVAILABLE", cm.exception.text)
        self.assertFalse(reader.running)

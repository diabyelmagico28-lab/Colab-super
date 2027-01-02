"""Portable source-contract checks; not a substitute for WebKit/Keychain on iOS."""
import re
import unittest
from pathlib import Path


class BrowserCheckpointSourceContract(unittest.TestCase):
    def setUp(self):
        self.source = Path("native/AppDelegate.swift").read_text()
        self.vault = self.source.split("private enum BrowserCheckpoints {", 1)[1].split(
            "@available(iOS 16.0, *)", 1
        )[0]

    def test_notebook_path_allowlists(self):
        # Execute the exact persisted-route path regexes from Swift against
        # representative paths. Foundation URLComponents parsing remains an
        # iOS acceptance test; this is source-contract evidence only.
        colab, kaggle = re.findall(r'pattern = "([^"]+)"', self.vault)
        for path in (
            "/", "/drive/note_1", "/drive/note-1/",
            "/github/owner/repo/blob/main/notebooks/Notebook.ipynb",
        ):
            self.assertIsNotNone(re.fullmatch(colab, path), path)
        for path in ("/", "/code", "/code/owner/notebook", "/code/owner/notebook/edit"):
            self.assertIsNotNone(re.fullmatch(kaggle, path), path)
        for path in ("/account/login", "/drive/a%2fb", "/drive/a?token=hidden",
                     "/drive/a#pair", "/drive/../b", "/oauth2/authorize"):
            self.assertIsNone(re.fullmatch(colab, path), path)
        for path in ("/settings/api", "/code/owner/note/delete", "/code/owner/note?key=x",
                     "/code/owner/note#token", "/code/owner/note/edit/confirm"):
            self.assertIsNone(re.fullmatch(kaggle, path), path)
        self.assertIn('return URL(string: "https://" + origin + path)', self.vault)
        self.assertIn('parts.port == nil', self.vault)
        self.assertIn('kSecAttrAccessibleWhenUnlockedThisDeviceOnly', self.vault)
        self.assertIn('partition.uuidString', self.vault)
        self.assertNotIn('hosts.v1', self.vault)

    def test_explicit_load_never_consumes_a_stored_url(self):
        page = self.source.split("private final class ProfilePage:", 1)[1]
        load = page.split('case "load", "restore":', 1)[1].split('case "recover":', 1)[0]
        self.assertIn('call.method == "restore" && self.restoreCheckpoint', load)
        self.assertLess(load.index("self.restoreCheckpoint = false"),
                        load.index("BrowserCheckpoints.restore(id, tab)"))
        self.assertIn('reply(browserError("checkpoint_read")); return', load)

    def test_close_disables_late_navigation_before_removal(self):
        close = self.source.split('if call.method == "forgetCheckpoint"', 1)[1].split(
            'guard let profile = call.arguments as? String', 1
        )[0]
        self.assertLess(close.index("forgetCheckpoint(tab)"),
                        close.index("BrowserCheckpoints.remove(id, tab)"))
        page = self.source.split("private final class ProfilePage:", 1)[1]
        self.assertIn("if checkpoint == tab { checkpoint = nil; restoreCheckpoint = false }", page)
        self.assertIn("if let tab = checkpoint", page)
        self.assertIn("try BrowserCheckpoints.clear(id)", self.source)

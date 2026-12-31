import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
import sqlite3
from aiohttp import web
from backend.factory import Factory
from backend.factory_ci import diagnoses, fix_python, fetch


class FactoryTest(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        a = SimpleNamespace(
            db=db,
            review=SimpleNamespace(root=str(self.root / "repo"), branch="main", commit="c" * 40),
            scope="p",
            pin=AsyncMock(),
            mode="write",
        )
        self.f = Factory(a)
        self.f.root = str(self.root)

    async def call(self, op, **fields):
        return await self.f.handle(dict(project="p", epoch="e", op=op, **fields), None)

    async def test_all_templates_are_reproducible(self):
        for kind in ["kotlin", "swift", "flutter"]:
            inputs = dict(kind=kind, name="demo_app")
            report = await self.call("preview", **inputs)
            self.assertFalse((self.root / report["folder"]).exists())
            saved = await self.call("create", approval=report["approval"], **inputs)
            self.assertEqual(saved, await self.call("create", approval=report["approval"], **inputs))
            folder = self.root / saved["folder"]
            for name, text in report["files"].items():
                self.assertEqual((folder / name).read_text(), text)
            (folder / name).write_text("changed")
            with self.assertRaises(web.HTTPConflict):
                await self.call("create", approval=report["approval"], **inputs)

    async def test_factory_rejects_symlink_root(self):
        alias = self.root / "alias"
        alias.symlink_to(self.root, target_is_directory=True)
        self.f.root = str(alias)
        inputs = dict(kind="flutter", name="demo_app")
        report = await self.call("preview", **inputs)
        self.assertFalse(report["configured"])
        with self.assertRaises(web.HTTPForbidden):
            await self.call("create", approval=report["approval"], **inputs)
        self.assertFalse((self.root / report["folder"]).exists())

    async def test_no_mutating_ci(self):
        for action in ["push", "shell", "build", "deploy", "dispatch", "release"]:
            with self.assertRaises(web.HTTPForbidden):
                await self.call(action)
        with self.assertRaises(web.HTTPForbidden):
            await self.call("create", approval="x", kind="flutter", name="demo")
        with self.assertRaises(web.HTTPBadRequest):
            await self.call("preview", kind="swift", name="../outside")

    def test_bounded_repair(self):
        log = 'lib/app.dart:13:7: Error: unknown\nFile "server.py", line 1\n  secret data'
        self.assertEqual(
            diagnoses(log), [dict(path="lib/app.dart", line=13), dict(path="server.py", line=1)]
        )
        self.assertEqual(fix_python("if True\n    pass", 1), "if True:\n    pass")
        with self.assertRaises(web.HTTPUnprocessableEntity):
            fix_python("if True:\n    pass", 1)

    async def test_github_log_redirect(self):
        class Response:
            def __init__(self, code):
                self.status = code
                self.headers = {"Location": "https://logs.blob.core.windows.net/a"}
                self.content = self

            async def __aenter__(self):
                return self

            async def __aexit__(self, *args):
                pass

            async def json(self):
                return dict(id=12, head_branch="main", head_sha="c" * 40, conclusion="failure")

            async def iter_chunked(self, n):
                yield b"lib/app.dart:21: Error: bad"

        calls = []

        def get(url, **kwargs):
            calls.append(kwargs)
            return Response(302 if url.endswith("/logs") else 200)

        client = SimpleNamespace(get=get)
        log = await fetch(client, "owner/repo", "12", "main", "c" * 40, "test")
        self.assertEqual(diagnoses(log)[0]["line"], 21)
        self.assertNotIn("headers", calls[-1])
        with self.assertRaises(web.HTTPConflict):
            await fetch(client, "owner/repo", "12", "other", "c" * 40, "test")

    async def test_approval_expires_and_is_bound(self):
        with patch("backend.factory.time.time", return_value=1000):
            p = await self.call("preview", kind="flutter", name="demo")
        with self.assertRaises(web.HTTPForbidden):
            await self.call("create", approval=p["approval"], kind="swift", name="demo")
        with self.assertRaises(web.HTTPForbidden):
            await self.call("create", approval=p["approval"], kind="flutter", name="demo")

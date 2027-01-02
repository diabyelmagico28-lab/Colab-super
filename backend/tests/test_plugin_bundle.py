import io
import json
import stat
import unittest
import zipfile

from backend.plugin_bundle import inspect_bundle, BundleError


def sample(**overrides):
    manifest = {"manifest_version": "0.2", "name": "example", "version": "1.0.0",
                "description": "example", "author": {"name": "test"},
                "server": {"type": "python", "entry_point": "server/main.py",
                           "mcp_config": {"command": "python3", "args": ["${__dirname}/server/main.py"]}}}
    manifest.update(overrides)
    return manifest


def bundle(manifest=None, extra=()):
    target = io.BytesIO()
    with zipfile.ZipFile(target, "w") as output:
        output.writestr("manifest.json", json.dumps(manifest or sample()))
        output.writestr("server/main.py", "# test")
        for k,v in extra:
            output.writestr(k,v)
    return target.getvalue()


class BundleTest(unittest.TestCase):
    def test_plain_python(self):
        meta = inspect_bundle(bundle())
        self.assertEqual(meta["name"], "example")
        self.assertEqual(meta["entry"], "server/main.py")
        self.assertTrue(meta["runnable"])
        self.assertEqual(meta["signature"], "unverified")

    def test_traversal_symlink_case_collision(self):
        symlink = zipfile.ZipInfo("link")
        symlink.create_system = 3
        symlink.external_attr = (stat.S_IFLNK | 0o777) << 16
        for extra in [[("../escaped", b"x")], [("/absolute", b"x")],
                      [(symlink, "x")], [("MANIFEST.JSON", b"x")],
                      [("server", b"x")], [("server/main.py/file", b"x")]]:
            with self.subTest(extra=extra), self.assertRaises(BundleError):
                inspect_bundle(bundle(extra=extra))

    def test_unknown_command_and_config_are_never_executed(self):
        for cmd in ["bash", "uv", "/usr/bin/python3"]:
            m = sample()
            m["server"]["mcp_config"]["command"] = cmd
            self.assertFalse(inspect_bundle(bundle(m))["runnable"])
        m = sample(user_config={"secret": {"type":"string","required":True}})
        self.assertFalse(inspect_bundle(bundle(m))["runnable"])

    def test_entry_must_exist(self):
        m = sample()
        m["server"]["entry_point"] = "a.py"
        with self.assertRaises(BundleError):
            inspect_bundle(bundle(m))

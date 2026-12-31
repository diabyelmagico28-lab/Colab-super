"""Regression suite: real authored subprocesses only; production never uses this runner."""
import asyncio
import sqlite3
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from backend.factory import Factory
from backend.isolated_repair import (
    Blocked, HARNESS, _module, _process, candidate_diff, repair_snapshot,
)

SOURCES = ["rates.py", "invoice.py"]
TESTS = ["tests/test_rates.py"]
HELD = ["tests/test_hidden.py"]
SOURCE = {
    "rates.py": "def charge(units):\n    return units * 2\n",
    "invoice.py": "from rates import charge\ndef invoice(units):\n    return charge(units) - 3\n",
}
SELECTED = {TESTS[0]: "import unittest\nfrom rates import charge\nclass A(unittest.TestCase):\n"
             "    def test_rate(self):\n        self.assertEqual(charge(2), 6)\n"}
HIDDEN = {HELD[0]: "import unittest\nfrom invoice import invoice\nclass Hidden(unittest.TestCase):\n"
          "    def test_unseen(self):\n        self.assertEqual(invoice(7), 24)\n"}
FILES = {**SOURCE, **SELECTED, **HIDDEN}
PARTIAL = {"rates.py": "def charge(units):\n    return units * 3\n"}
FIXED = {**PARTIAL, "invoice.py": "from rates import charge\ndef invoice(units):\n    return charge(units) + 3\n"}


class AuthoredRunner:
    """Exact synthetic fixtures only, no external/model-generated code."""
    def __init__(self):
        self.roots = []
        self.calls = []

    async def run(self, root, paths):
        actual = {str(p.relative_to(root)): p.read_text() for p in root.rglob("*.py")}
        group = SELECTED if paths == TESTS else HIDDEN if paths == HELD else None
        assert group is not None
        assert actual in [{**SOURCE, **group, **candidate} for candidate in ({}, PARTIAL, FIXED)]
        self.roots.append(root.parent)
        self.calls.append((root.name, paths))
        harness = root.parent / "runner.py"
        harness.write_text(HARNESS)
        return await _process([sys.executable, "-I", "-S", "-B", str(harness), str(root),
                               *map(_module, paths)], root, 8)


class IndependentRepairTests(unittest.IsolatedAsyncioTestCase):
    async def factory_run(self, candidate):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        runner = AuthoredRunner()
        agent = SimpleNamespace(db=db, scope="p", pin=AsyncMock(), mode="write",
            lock=asyncio.Lock(), review=SimpleNamespace(root="/unused", branch="main", commit="a"*40),
            jobs=None, _scoped_source=AsyncMock(side_effect=lambda p,e: (FILES[p],0)))
        factory = Factory(agent)
        calls = []

        async def propose(jobs, client, files, tests, diagnosis):
            calls.append(1)
            self.assertEqual(files, SOURCE)
            self.assertEqual(tests, SELECTED)
            self.assertNotIn(HELD[0], str(diagnosis))
            self.assertNotIn("Hidden", str(diagnosis))
            return candidate

        request = dict(op="complex", project="p", epoch="e", sources=SOURCES,
                       tests=TESTS, verificationTests=HELD)
        # Patch only the execution mechanism, not the repair engine or endpoint.
        # The actual Factory handler, snapshot gating and report logic run.
        with patch.dict("os.environ", {"COLAB_AGENT_COMPLEX_REPAIR":"1"}), \
             patch("backend.isolated_repair.SandboxRunner", return_value=runner), \
             patch("backend.factory.propose_bundle", side_effect=propose):
            result = await factory.handle(request, None)
        self.assertEqual(calls, [1])
        self.assertEqual(runner.calls, [("baseline", TESTS), ("independent-baseline", HELD),
            ("trial-1", TESTS), ("independent-trial-1", HELD)])
        self.assertTrue(all(not root.exists() for root in runner.roots))
        self.assertEqual(result["baseline"]["failures"], 1)
        self.assertEqual(result["verificationBaseline"]["failures"], 1)
        self.assertEqual(result["attempts"][0]["result"]["failures"], 0)
        self.assertNotIn("locations", result["verificationBaseline"])
        self.assertNotIn("locations", result["attempts"][0]["verification"])
        return result, db

    async def test_actual_factory_holdout_rejects_partial_and_persists_counts(self):
        result, db = await self.factory_run(PARTIAL)
        self.assertEqual(result["status"], "blocked")
        self.assertEqual(result["reason"], "independent_verification_failed")
        self.assertEqual(result["attempts"][0]["verification"]["failures"], 1)
        self.assertEqual(result["diff"], {})
        stored = db.execute("SELECT data FROM complex_reports").fetchone()[0]
        self.assertIn("verificationBaseline", stored)
        self.assertNotIn(HELD[0], stored)
        self.assertNotIn("Hidden", stored)
        self.assertNotIn("return units", stored)

    async def test_actual_factory_independent_green_returns_review_only(self):
        result, db = await self.factory_run(FIXED)
        self.assertEqual(result["status"], "review")
        self.assertTrue(result["independentlyVerified"])
        self.assertEqual(result["attempts"][0]["verification"]["failures"], 0)
        self.assertEqual(set(result["diff"]), set(SOURCES))
        self.assertEqual(db.execute("SELECT count(*) FROM repairs").fetchone()[0], 0)

    async def test_missing_overlap_and_duplicate_holdout_fail_before_execution(self):
        async def never(*args):
            self.fail("generator must not run")
        for paths, files, code in [
            ([], {**SOURCE, **SELECTED}, "independent_verification_required"),
            (TESTS, {**SOURCE, **SELECTED}, "invalid_selection"),
            (HELD, {**SOURCE, **SELECTED, HELD[0]: SELECTED[TESTS[0]]}, "independent_duplicate_tests"),
        ]:
            runner = AuthoredRunner()
            result = await repair_snapshot(files, SOURCES, TESTS, never, runner=runner,
                                           verification_tests=paths)
            self.assertEqual(result["reason"], code)
            self.assertEqual(runner.calls, [])
        result = await repair_snapshot({**SOURCE, **SELECTED}, SOURCES, TESTS, never)
        self.assertEqual(result["reason"], "independent_verification_required")

    def test_fixed_shapes_reject_maps_exact_branches_and_moved_constants(self):
        source = {"x.py": "def old():\n    return 7\ndef f(x):\n    return x*2\n"}
        for body in (
            "return {2:4, 5:10}[x]", "return [4, 10][x]", "return 7",
            "if x == 2:\n        return x*2\n    return x+3",
            "match x:\n        case 2:\n            return x*2\n    return x+3",
        ):
            patch_text = "def old():\n    return 7\ndef f(x):\n    " + body + "\n"
            with self.assertRaises(Blocked) as raised:
                candidate_diff(source, {"x.py": patch_text}, ["x.py"])
            self.assertEqual(raised.exception.code, "test_specific_patch")
        self.assertTrue(candidate_diff(source, {"x.py": source["x.py"].replace("x*2", "x*3")}, ["x.py"])[0])

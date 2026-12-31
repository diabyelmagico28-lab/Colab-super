import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch
from types import SimpleNamespace
import asyncio
import sqlite3
from aiohttp import web
from backend.factory import Factory

from backend.isolated_repair import Blocked, candidate_diff, repair_snapshot, validate_selection, SandboxRunner

FILES = {
    "one.py": "def total(x):\n    return x-1\n",
    "two.py": "def fee(x):\n    return x-2\n",
    "tests/test_both.py": "import unittest\n",
}
SOURCES = ["one.py", "two.py"]
TESTS = ["tests/test_both.py"]

def result(*, failures=1, names=None, skipped=0):
    return dict(tests=2, failures=failures, errors=0, skipped=skipped, unexpected=0,
                expected=0, loaderErrors=0, names=names or ["test.one", "test.two"],
                locations=[["one.py", 2]])


class Runner:
    def __init__(self, results):
        self.results = iter(results)
        self.roots = []
        self.snapshots = []

    async def run(self, folder, tests):
        self.roots.append(folder.parent)
        self.snapshots.append({str(p.relative_to(folder)): p.read_text()
                               for p in folder.rglob("*.py")})
        return next(self.results)


class EngineTests(unittest.IsolatedAsyncioTestCase):
    async def test_two_files_and_cleanup_after_success(self):
        runner = Runner([result(), result(), result(failures=0)])
        proposals = iter([{"one.py": "def total(x):\n    return x+1\n"},
                          {"one.py": "def total(x):\n    return x+1\n",
                           "two.py": "def fee(x):\n    return x+2\n"}])
        async def propose(source, tests, failure):
            self.assertEqual(source, {p: FILES[p] for p in SOURCES})
            self.assertEqual(tests, {p: FILES[p] for p in TESTS})
            return next(proposals)
        answer = await repair_snapshot(FILES, SOURCES, TESTS, propose, runner=runner)
        self.assertEqual(answer["status"], "review")
        self.assertEqual(set(answer["diff"]), set(SOURCES))
        self.assertEqual(len(answer["attempts"]), 2)
        self.assertTrue(all(t[TESTS[0]] == FILES[TESTS[0]] for t in runner.snapshots))
        self.assertTrue(all(not root.exists() for root in runner.roots))
        self.assertIn("return x-1", FILES["one.py"])

    async def test_failed_and_repeated_candidate_returns_no_diff(self):
        for repeat in (False, True):
            runner = Runner([result(), result(), result(), result()])
            counter = 0
            async def propose(*args):
                nonlocal counter
                counter += 1
                return {"one.py": f"def total(x):\n    return x+{1 if repeat else counter}\n"}
            response = await repair_snapshot(FILES, SOURCES, TESTS, propose, runner=runner)
            self.assertEqual(response["reason"], "repeated_patch" if repeat else "attempt_limit")
            self.assertEqual(response["diff"], {})
            self.assertEqual(counter, 2 if repeat else 3)
            self.assertTrue(all(not root.exists() for root in runner.roots))

    async def test_no_reproduction_or_changed_tests_never_approve(self):
        async def candidate(*args):
            return {"one.py": "def total(x):\n    return x+1\n"}
        for results, code in [([result(failures=0)], "baseline_not_reproduced"),
                              ([result(skipped=1)], "baseline_not_reproduced"),
                              ([result(), result(failures=0, names=["a", "b"])], "test_set_changed")]:
            runner = Runner(results)
            response = await repair_snapshot(FILES, SOURCES, TESTS, candidate, runner=runner)
            self.assertEqual(response["reason"], code)
            self.assertEqual(response["diff"], {})
            self.assertTrue(all(not root.exists() for root in runner.roots))

    async def test_missing_sandbox_never_calls_model(self):
        async def refuse(*args):
            self.fail("must not call local model when isolation is unavailable")
        runner = SandboxRunner()
        with patch.object(runner, "command", side_effect=Blocked("sandbox_unavailable")):
            response = await repair_snapshot(FILES, SOURCES, TESTS, refuse, runner=runner)
        self.assertEqual(response["reason"], "sandbox_unavailable")
        self.assertEqual(response["diff"], {})

    async def test_sensitive_snapshot_rejected_before_execution_or_model(self):
        files={**FILES,"one.py":"password = 'fixture-private-placeholder'\n"}
        runner=Runner([])
        async def refuse(*args):
            self.fail("unsafe snapshot cannot reach model")
        answer=await repair_snapshot(files,SOURCES,TESTS,refuse,runner=runner)
        self.assertEqual(answer["reason"],"unsafe_content")
        self.assertEqual(answer["diff"],{})
        self.assertFalse(runner.roots)
        self.assertNotIn("fixture-private-placeholder",str(answer))

    def test_boundary_checks(self):
        for bad in (["../one.py"], ["/one.py"], ["tests/test_bad.py"], ["secrets.py"], ["one.py"]*6):
            with self.assertRaises(Blocked):
                validate_selection(bad, TESTS)
        for patch in (
            {TESTS[0]: "# disable tests"},
            {"one.py": "import socket\ndef total(x):\n    return x+1\n"},
            {"one.py": "def total(x):\n    return eval('42')\n"},
            {"one.py": "def total(x):\n    assert False\n    return x\n"},
            {"one.py": "def total(x):\n    return x\n"+"# extra\n"*151},
            {"one.py": "def total(x):\n    token = 'ghp_" + "x"*36 + "'\n    return x\n"},
            {"one.py": "def total(x):\n    return 42\n"},
        ):
            with self.assertRaises(Blocked):
                candidate_diff(FILES, patch, SOURCES)


class FactoryComplexTests(unittest.IsolatedAsyncioTestCase):
    async def test_explicit_opt_in_scope_and_report_only(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        agent = SimpleNamespace(db=db, scope="p", pin=AsyncMock(), mode="write",
            lock=asyncio.Lock(), review=SimpleNamespace(root="/unused", branch="main", commit="a"*40),
            jobs=None, _scoped_source=AsyncMock(side_effect=lambda p,e: (FILES[p],0)))
        factory = Factory(agent)
        request=dict(op="complex", project="p", epoch="e", sources=SOURCES, tests=TESTS)
        with patch.dict("os.environ", {"COLAB_AGENT_COMPLEX_REPAIR":"0"}):
            with self.assertRaises(web.HTTPForbidden):
                await factory.handle(request, None)
        with patch.dict("os.environ", {"COLAB_AGENT_COMPLEX_REPAIR":"1"}):
            report=dict(status="blocked", reason="sandbox_unavailable", baseline=None, attempts=[], diff={})
            with patch("backend.factory.repair_snapshot", AsyncMock(return_value=report)) as engine:
                result=await factory.handle(request, None)
                self.assertEqual(result["status"], "blocked")
                self.assertEqual(result["diff"], {})
                key = result["reportId"]
                saved = await factory.handle(dict(op="complexReport",project="p",epoch="e",id=key),None)
                self.assertEqual(saved["reportId"], key)
                self.assertEqual(saved["diff"], {})
                self.assertEqual(saved["reason"], "sandbox_unavailable")
                stored=db.execute("SELECT data FROM complex_reports").fetchone()[0]
                self.assertNotIn("diff",stored)
                self.assertNotIn("one.py",stored)
                agent.scope="other"
                with self.assertRaises(web.HTTPNotFound):
                    await factory.handle(dict(op="complexReport",project="p",epoch="e",id=key),None)
                agent.scope="p"
                for _ in range(21):
                    factory._complex_result({"project":"p"},report)
                self.assertEqual(db.execute("SELECT count(*) FROM complex_reports").fetchone()[0],20)
                self.assertIsNone(db.execute("SELECT data FROM complex_reports WHERE id=?",(key,)).fetchone())
                self.assertEqual(engine.await_args.args[0], FILES)
                self.assertEqual(engine.await_args.kwargs["max_attempts"], 3)
            agent.mode="read"
            with self.assertRaises(web.HTTPForbidden):
                await factory.handle(request, None)
        self.assertEqual(db.execute("SELECT count(*) FROM repairs").fetchone()[0],0)

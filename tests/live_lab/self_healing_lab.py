"""Opt-in synthetic repair lab. No user project or untrusted test code is executed."""
import asyncio
import os
from pathlib import Path
import subprocess
import sys
import tempfile

# Run as python tests/live_lab/self_healing_lab.py from repository root.
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from backend.isolated_repair import (HARNESS, SandboxRunner, _process, _module,
                                     repair_snapshot)

INITIAL = {
    "rates.py": "def charge(units):\n    return units * 2\n",
    "invoice.py": "from rates import charge\n\ndef invoice(units):\n    return charge(units) - 3\n",
    "tests/test_invoice.py": "import unittest\nfrom invoice import invoice\nclass Bills(unittest.TestCase):\n"
        "    def test_small(self):\n        self.assertEqual(invoice(2), 9)\n"
        "    def test_large(self):\n        self.assertEqual(invoice(5), 18)\n",
}
HOLDOUT = {"tests/test_independent_invoice.py": "import unittest\nfrom invoice import invoice\nclass IndependentBills(unittest.TestCase):\n"
        "    def test_unseen(self):\n        self.assertEqual(invoice(3), 12)\n"
        "    def test_zero(self):\n        self.assertEqual(invoice(0), 3)\n"}
VERIFICATION = list(HOLDOUT)
ALL_FILES = {**INITIAL, **HOLDOUT}
FIRST = {"rates.py": "def charge(units):\n    return units * 3\n"}
SECOND = {**FIRST, "invoice.py": "from rates import charge\n\ndef invoice(units):\n    return charge(units) + 3\n"}
BAD = {"rates.py": "def charge(units):\n    return units * 5\n"}
SOURCES = ["rates.py", "invoice.py"]
TESTS = ["tests/test_invoice.py"]

class AuthoredFixtureRunner:
    """Only exact, locally-authored fixture variants may execute without bwrap.

    This alternative lives exclusively in live_lab, not production. No model or
    input can supply executable content. The production sandbox gate is tested
    separately and must fail closed on unavailable isolation.
    """
    def __init__(self):
        self.roots = []
        self.selected = [INITIAL, {**INITIAL, **FIRST}, {**INITIAL, **SECOND}, {**INITIAL, **BAD}]
        hidden = {p: INITIAL[p] for p in SOURCES} | HOLDOUT
        self.independent = [hidden, {**hidden, **SECOND}]
    async def run(self, root, tests):
        files = {str(p.relative_to(root)): p.read_text() for p in root.rglob("*.py")}
        if not ((tests == TESTS and files in self.selected) or
                (tests == VERIFICATION and files in self.independent)):
            raise AssertionError("fixture not authorized")
        self.roots.append(root.parent)
        harness = root.parent / "runner.py"
        harness.write_text(HARNESS)
        return await _process([sys.executable, "-I", "-S", "-B", str(harness), str(root),
                               *map(_module, tests)], root, 8)

async def run():
    with tempfile.TemporaryDirectory(prefix="super-heal-lab-") as tmp:
        lab = Path(tmp)
        def git(*args):
            return subprocess.check_output(["git", "-C", str(lab), *args],
                env={"PATH": os.defpath, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull},
                stderr=subprocess.DEVNULL)
        git("init", "-q")
        for name, text in ALL_FILES.items():
            p = lab / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(text)
        git("add", *ALL_FILES)
        before = git("write-tree")
        status = git("status", "--porcelain")
        runner = AuthoredFixtureRunner()
        values = iter([FIRST, SECOND])
        async def propose(sources, tests, diagnosis):
            assert tests == {p: INITIAL[p] for p in TESTS}
            assert all(p not in str(diagnosis) for p in VERIFICATION)
            return next(values)
        answer = await repair_snapshot(ALL_FILES, SOURCES, TESTS, propose, runner=runner, verification_tests=VERIFICATION)
        assert answer["status"] == "review" and len(answer["diff"]) == 2
        assert answer["baseline"]["failures"] == 2
        assert answer["attempts"][-1]["result"]["failures"] == 0
        assert answer["independentlyVerified"] is True
        assert answer["verificationBaseline"]["failures"] == 2
        assert answer["attempts"][-1]["verification"]["failures"] == 0
        assert all(not p.exists() for p in runner.roots)
        print("PASSED authored fixture: 2 targeted + 2 independent failing tests -> 4 passing; 2 files / 2 attempts; temp copies removed")

        failing = AuthoredFixtureRunner()
        async def bad(*_):
            return BAD
        rollback = await repair_snapshot(ALL_FILES, SOURCES, TESTS, bad, runner=failing, verification_tests=VERIFICATION)
        assert rollback["reason"] == "repeated_patch" and rollback["diff"] == {}
        assert all(not p.exists() for p in failing.roots)
        print("PASSED repeated bad patch: no diff returned; temporary copies removed")

        async def huge(*_):
            return {"rates.py": "def charge(units):\n    return units\n" + "# filler\n"*151}
        oversized = await repair_snapshot(ALL_FILES, SOURCES, TESTS, huge, runner=runner, verification_tests=VERIFICATION)
        assert oversized["reason"] == "patch_limit" and not oversized["diff"]
        assert all(not p.exists() for p in runner.roots)
        assert git("write-tree") == before and git("status", "--porcelain") == status
        assert all((lab/p).read_text() == text for p, text in ALL_FILES.items())
        print("PASSED oversized patch rejected; synthetic Git tree/status/files unchanged")

        values = iter([FIRST, SECOND])
        sandbox = await repair_snapshot(ALL_FILES, SOURCES, TESTS, propose, runner=SandboxRunner(), verification_tests=VERIFICATION)
        if sandbox["status"] == "review":
            print("PASSED actual Linux system sandbox: synthetic repair verified")
        elif sandbox["reason"] in ("sandbox_unavailable", "runner_unavailable"):
            print(f"SKIPPED actual Linux system sandbox: {sandbox['reason']}; production execution remains unavailable")
        else:
            raise AssertionError(f"sandbox fixture failed: {sandbox['reason']}")
        print("SKIPPED local-model proposal: no configured/verified local provider in this lab")
    assert not lab.exists()
    print("PASSED independent synthetic repository removed")

if __name__ == "__main__":
    if os.getenv("RUN_LIVE_TESTS") != "1":
        print("SKIPPED self-healing live lab: RUN_LIVE_TESTS is not 1")
    else:
        asyncio.run(run())

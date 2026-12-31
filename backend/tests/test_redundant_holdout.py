"""Duplicate-screen regression tests; no test source is executed here."""
import unittest
from backend.isolated_repair import _normal_test_fingerprint, repair_snapshot

SOURCE = {"invoice.py": "def invoice(units):\n    return units * 2 - 3\n"}
TARGET = """import unittest
from invoice import invoice
class Cases(unittest.TestCase):
    def test_amount(self):
        amount = invoice(2)
        self.assertEqual(amount, 9)
"""
RENAME = '''"""Copied test fixture."""
import unittest
from invoice import invoice   # cosmetic comment

class OtherName(unittest.TestCase):
    """Another cosmetic string."""
    def test_renamed(case):
        """Same case, different names."""
        value = invoice(2)
        case.assertEqual(value, 9)
'''
SELECTED = ["tests/test_target.py"]
INDEPENDENT = ["tests/test_independent.py"]


class NoExecution:
    async def run(self, *_):
        raise AssertionError("duplicate or malformed selection must be blocked before execution")


class RedundantHoldoutTests(unittest.IsolatedAsyncioTestCase):
    async def test_actual_engine_blocks_cosmetic_copies_before_runner_or_model(self):
        async def propose(*_):
            self.fail("model must not see an invalid holdout")
        for duplicate in ("# copied\n" + TARGET, RENAME,
                          TARGET.replace("invoice(2)", "invoice( 2 )")):
            files = {**SOURCE, SELECTED[0]: TARGET, INDEPENDENT[0]: duplicate}
            result = await repair_snapshot(files, list(SOURCE), SELECTED, propose,
                                           runner=NoExecution(), verification_tests=INDEPENDENT)
            self.assertEqual(result["reason"], "independent_duplicate_tests")
            self.assertEqual(result["status"], "blocked")
            self.assertIsNone(result["baseline"])
            self.assertEqual(result["attempts"], [])
            self.assertEqual(result["diff"], {})

    async def test_actual_engine_malformed_tests_block_without_execution(self):
        async def propose(*_):
            self.fail("model must not run")
        for selected, hidden in ((TARGET, "def not_valid(:\n"), ("return 4\n", RENAME)):
            result = await repair_snapshot(
                {**SOURCE, SELECTED[0]: selected, INDEPENDENT[0]: hidden},
                list(SOURCE), SELECTED, propose, runner=NoExecution(),
                verification_tests=INDEPENDENT)
            self.assertEqual(result["reason"], "invalid_selection")
            self.assertEqual(result["diff"], {})

    def test_distinct_inputs_assertions_imports_and_dataflow_not_collapsed(self):
        reference = _normal_test_fingerprint(TARGET)
        self.assertEqual(reference, _normal_test_fingerprint(RENAME))
        for different in (
            TARGET.replace("invoice(2)", "invoice(3)"),
            TARGET.replace("amount, 9", "amount, 10"),
            TARGET.replace("assertEqual", "assertNotEqual"),
            TARGET.replace("from invoice import invoice", "from other import invoice"),
            TARGET.replace("self.assertEqual(amount, 9)", "self.assertEqual(9, amount)"),
            TARGET.replace("amount = invoice(2)", "amount = invoice(2) + 1"),
            TARGET.replace("self.assertEqual(amount, 9)", "self.assertEqual(amount, 9)\n        self.assertEqual(invoice(3), 12)"),
        ):
            self.assertNotEqual(reference, _normal_test_fingerprint(different))

    def test_non_cosmetic_string_data_and_reference_names_stay_distinct(self):
        with_data = TARGET.replace("invoice(2)", "invoice('value')")
        self.assertNotEqual(_normal_test_fingerprint(with_data),
                            _normal_test_fingerprint(with_data.replace("'value'", "'other'")))
        with_reference = TARGET + "\nassert Cases is not None\n"
        self.assertNotEqual(_normal_test_fingerprint(with_reference),
                            _normal_test_fingerprint(TARGET))

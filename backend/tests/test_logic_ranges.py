import unittest
from aiohttp import web
from backend.logic_repair import repair


class Ranges(unittest.TestCase):
    def test_nested_definition_is_unsupported(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("def f(x):\n def nested(): return 1\n return x > 1", [[0, False], [1, True], [2, True]])

    def test_two_range_boundaries(self):
        source = "def eligible(x):\n    return 10 < x < 20  # limits\n"
        cases = [[x, 10 <= x <= 20] for x in (8, 9, 10, 11, 19, 20, 21, 22)]
        result = repair(source, cases)
        self.assertEqual(result["source"], source.replace(" < ", " <= "))
        self.assertEqual((result["before"], result["after"], result["edits"]), (2, 0, 2))

    def test_range_short_circuit(self):
        source = "def f(x):\n return 0 < x < 9 // x"
        cases = [[x, 0 < x <= 9 // x] for x in (0, 1, 2, 3, 4, 6)]
        self.assertEqual(repair(source, cases)["source"], source.replace("x < 9", "x <= 9"))

    def test_ambiguous_comparison(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("def f(x):\n return 0 < x < 10", [[1, False], [2, False], [3, False]])

    def test_dart_range_preserves_surrounding_source(self):
        cases = [[x, 10 <= x <= 20] for x in (8, 9, 10, 11, 19, 20, 21, 22)]
        for body in ("=> x > 10 && x < 20;", "{ return x > 10 && x < 20; }"):
            source = "bool eligible(int x) " + body
            result = repair(source, cases)
            self.assertEqual(result["source"], source.replace("x > ", "x >= ").replace("x < ", "x <= "))
            self.assertEqual((result["before"], result["after"], result["edits"]), (2, 0, 2))

    def test_dart_join(self):
        source = "bool outside(int n) => n < -1 && n > 1;"
        cases = [[n, abs(n) > 1] for n in range(-3, 4)]
        self.assertEqual(repair(source, cases)["source"], source.replace("&&", "||"))

    def test_dart_multiple_inputs(self):
        source = "bool canPay(int age, int balance, int price) => age > 18 && balance > price;"
        cases = [[a, b, p, a >= 18 and b >= p] for a in (17, 18, 19)
                 for b in (2, 3, 4) for p in (2, 3)]
        result = repair(source, cases)
        self.assertEqual(result["source"], source.replace(" > ", " >= "))
        self.assertEqual((result["edits"], result["after"]), (2, 0))

    def test_dart_reject_unknown_name_even_if_unreachable(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("bool f(int x, int y) => x > 0 || unknown < y;",
                   [[1, 0, True], [0, 0, True], [2, 1, True]])

    def test_python_unknown_name_in_unobserved_arm(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("def f(x):\n if x < 0: return missing\n return x > 1",
                   [[0, False], [1, True], [2, True]])

    def test_partial_assignment_on_unobserved_path(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("def f(x):\n if x >= 0: y = x\n return y > 1",
                   [[0, False], [1, True], [2, True]])

    def test_early_return_leaves_defined_value(self):
        source = "def f(x):\n if x < 0: return False\n else: y = x\n return y > 1"
        result = repair(source, [[-1, False], [0, False], [1, True], [2, True]])
        self.assertEqual(result["source"], source.replace("y >", "y >="))

    def test_unobserved_implicit_none(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("def f(x):\n if x >= 0: return x > 1", [[0, False], [1, True], [2, True]])

    def test_annotated_missing_name(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("def f(x: Missing):\n return x > 1", [[0, False], [1, True], [2, True]])

    def test_compound_dart_guard_and_cost(self):
        source = ("int fee(int age, int count) {\n"
                  "  if (age > 18 &&\n      count > 0) { return count + 5; }\n"
                  "  else { return 0; }\n}")
        rows = [[a, n, n * 5 if a >= 18 and n > 0 else 0]
                for a in (17, 18, 19) for n in (-2, 0, 1, 3)]
        result = repair(source, rows)
        self.assertEqual(result["source"], source.replace("age >", "age >=").replace("+ 5", "* 5"))
        self.assertEqual((result["edits"], result["after"]), (2, 0))

    def test_wrapped_return_keeps_lines(self):
        source = "int calc(int x) { if (x < 0) return 0; return x +\n  2; }"
        result = repair(source, [[-1, 0], [0, 0], [1, 2], [3, 6]])
        self.assertEqual(result["source"], source.replace("+", "*"))

    def test_single_join_in_chain(self):
        source = "def eligible(a,b,c):\n return a > 0 and b > 0 and c > 0"
        rows = [[a, b, c, a > 0 or b > 0 and c > 0]
                for a in (-1, 1) for b in (-1, 1) for c in (-1, 1)]
        result = repair(source, rows)
        self.assertEqual(result["source"], "def eligible(a,b,c):\n return a > 0 or (b > 0 and c > 0)")
        self.assertEqual(result["edits"], 1)

    def test_two_joins_count_separately(self):
        from itertools import product
        result = repair("def f(a,b,c):\n return a and b and c",
                        [[*v, int(any(v))] for v in product((0, 1), repeat=3)])
        self.assertEqual(result["edits"], 2)

    def test_three_joins_exceed_budget(self):
        from itertools import product
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("def f(a,b,c,d):\n return a and b and c and d",
                   [[*v, int(any(v))] for v in product((0, 1), repeat=4)])

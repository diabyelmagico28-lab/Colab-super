import copy
import unittest
from aiohttp import web


def spec(title="Book Tracker", count="books", add="plus", reset="clear",
         add_label="Add book", reset_label="Clear", start=0):
    return {"title": title, "requirements": [
        f"On launch display title '{title}'; Display count '{start}' in ValueKey('{count}')",
        f"Tap '{add_label}' ValueKey('{add}') to increment by one each tap",
        f"Two taps show '{start+2}'",
        f"Tap '{reset_label}' ValueKey('{reset}') from count {start+2}; count shows '{start}'",
        "No network", "No accounts", "No persistence", "No other features"],
        "acceptance": [
        f"Launch the app => The app displays the title '{title}'; The app displays the count '{start}' in the widget with the key '{count}'",
        f"Tap the '{add_label}' button with the key '{add}' => The count displayed in the widget with the key '{count}' increments by one",
        f"Tap the '{add_label}' button with the key '{add}' twice => The count displayed in the widget with the key '{count}' shows '{start+2}'",
        f"Tap the '{reset_label}' button with the key '{reset}' => The count displayed in the widget with the key '{count}' resets to '{start}'",
        f"Disconnect network, then Tap the '{add_label}' button with the key '{add}' => The count displayed in the widget with the key '{count}' increments by one; operation succeeds offline without network access.",
        f"Without an account, Tap the '{add_label}' button with the key '{add}' => The count displayed in the widget with the key '{count}' increments by one; no account or login is required.",
        f"Tap the '{add_label}' button with the key '{add}'; close and restart the app => The changed state is not retained; the app returns to its specified initial state.",
        "Exercise the requested workflows and inspect available features => No other features beyond the owner's specification are available."],
        "questions": []}


class MandatoryContractTests(unittest.TestCase):
    def test_contract_from_approved_requirements_not_app_source(self):
        from backend.mandatory_acceptance import compile_contract
        c = compile_contract(spec(start=5))
        self.assertEqual((c.initial,c.count_key,c.increment_key,c.reset_key),(5,"books","plus","clear"))
        self.assertEqual(c.requirement_indices,tuple(range(8)))
        self.assertEqual(c.external_review,("network_policy","account_policy","feature_scope","process_restart"))

    def test_mismatched_example_or_acceptance_fails_closed(self):
        from backend.mandatory_acceptance import compile_contract
        for edit in (
            lambda s:s["requirements"].__setitem__(2,"Two taps show '99'"),
            lambda s:s["requirements"].__setitem__(3,"Tap 'Clear' ValueKey('clear') from count 2; count shows '99'"),
            lambda s:s["acceptance"].__setitem__(2,s["acceptance"][2].replace("'2'","'99'")),
            lambda s:s["acceptance"].pop(),
            lambda s:s["requirements"].__setitem__(3,s["requirements"][3].replace("'clear'","'plus'")),
            lambda s:s["requirements"].append("No extra conditions")):
            candidate=spec();edit(candidate)
            with self.subTest(candidate=candidate),self.assertRaises(web.HTTPUnprocessableEntity):
                compile_contract(candidate)

    def test_unknown_specs_do_not_claim_symbolic_coverage(self):
        from backend.mandatory_acceptance import compile_contract
        self.assertIsNone(compile_contract({"requirements":["show a list"],"acceptance":["view => shows items"]}))
        s=spec();s["requirements"][1]="Tap plus twice to increment by five"
        self.assertIsNone(compile_contract(s))

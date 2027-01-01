"""Compile an explicit, approved counter contract without consulting a model.

This is a deliberately narrow grammar, not free-form natural language parsing.
Unrecognized specs retain the legacy independent-test path. A recognized but
inconsistent contract is rejected; it cannot silently lose a requirement.
Widget tests do not certify global network/account/feature policy or an OS
process restart. Those obligations remain separately identified.
"""
from dataclasses import dataclass
import re
from aiohttp import web

_KEY = r"([A-Za-z0-9_-]{2,64})"
_LABEL = r"([^'\r\n]{1,80})"
_NUMBER = r"(0|[1-9][0-9]{0,3})"
_LAUNCH = re.compile(r"On launch display title '"+_LABEL+r"'; Display count '"+_NUMBER+r"' in ValueKey\('"+_KEY+r"'\)")
_INCREMENT = re.compile(r"Tap '"+_LABEL+r"' ValueKey\('"+_KEY+r"'\) to increment by one each tap")
_TWO = re.compile(r"Two taps show '"+_NUMBER+r"'")
_RESET = re.compile(r"Tap '"+_LABEL+r"' ValueKey\('"+_KEY+r"'\) from count "+_NUMBER+r"; count shows '"+_NUMBER+r"'")
_POLICIES = ("No network", "No accounts", "No persistence", "No other features")


@dataclass(frozen=True)
class CounterContract:
    title: str
    initial: int
    count_key: str
    increment_label: str
    increment_key: str
    reset_label: str
    reset_key: str
    requirement_indices: tuple
    external_review: tuple


def compile_contract(spec):
    """Return a contract only when *all* approved text matches its semantics.

    Existing approval binds the original proposal bytes; this compiler works
    solely from that proposal and never sees code, visible tests, or failures.
    """
    req = spec.get("requirements", [])
    if not isinstance(req,list) or len(req)<2 or not all(isinstance(x,str) for x in req):
        return None
    launch = _LAUNCH.fullmatch(req[0])
    increment = _INCREMENT.fullmatch(req[1])
    if not launch or not increment:
        return None
    try:
        if len(req)!=8 or tuple(req[4:])!=_POLICIES or spec.get("questions")!=[]:
            raise ValueError()
        title,start,count = launch.groups()
        add_label,add = increment.groups()
        two = _TWO.fullmatch(req[2])
        reset = _RESET.fullmatch(req[3])
        if not two or not reset:
            raise ValueError()
        reset_label,clear,pre,post = reset.groups()
        initial=int(start);after=initial+2
        if (spec.get("title")!=title or int(two[1])!=after or int(pre)!=after
                or int(post)!=initial or len({count,add,clear})!=3
                or len({title,add_label,reset_label})!=3 or initial>9995):
            raise ValueError()
        # Strict canonical acceptance forms. Do not ignore contradictory
        # examples, qualifications or extra obligations in free-form text.
        expected=[
            f"Launch the app => The app displays the title '{title}'; The app displays the count '{start}' in the widget with the key '{count}'",
            f"Tap the '{add_label}' button with the key '{add}' => The count displayed in the widget with the key '{count}' increments by one",
            f"Tap the '{add_label}' button with the key '{add}' twice => The count displayed in the widget with the key '{count}' shows '{after}'",
            f"Tap the '{reset_label}' button with the key '{clear}' => The count displayed in the widget with the key '{count}' resets to '{start}'",
            f"Disconnect network, then Tap the '{add_label}' button with the key '{add}' => The count displayed in the widget with the key '{count}' increments by one; operation succeeds offline without network access.",
            f"Without an account, Tap the '{add_label}' button with the key '{add}' => The count displayed in the widget with the key '{count}' increments by one; no account or login is required.",
            f"Tap the '{add_label}' button with the key '{add}'; close and restart the app => The changed state is not retained; the app returns to its specified initial state.",
            "Exercise the requested workflows and inspect available features => No other features beyond the owner's specification are available.",
        ]
        if spec.get("acceptance")!=expected:
            raise ValueError()
        return CounterContract(title,initial,count,add_label,add,reset_label,clear,
            tuple(range(8)),("network_policy","account_policy","feature_scope","process_restart"))
    except (ValueError,TypeError,KeyError):
        raise web.HTTPUnprocessableEntity() from None

def _step(op,k="",v="",n=0):
    return {"op":op,"k":k,"v":v,"n":n}


def mandatory_cases(c):
    """Trusted action graph. Test expectations come from approved arithmetic,
    never from app source or a model's predicted answers."""
    def count(offset=0):
        return _step("expect",c.count_key,str(c.initial+offset))
    def tap(key,n=1):
        return _step("tap",key,n=n)
    return {"cases":[
        {"name":"Required R1-R4: launch, increment and reset",
         "steps":[_step("expect",v=c.title),count(),
                  _step("expect",c.increment_key,c.increment_label),
                  _step("expect",c.reset_key,c.reset_label),
                  tap(c.increment_key),count(1),tap(c.increment_key),count(2),
                  tap(c.reset_key),count(),
                  tap(c.increment_key,4),count(4),tap(c.reset_key),count()]},
        {"name":"Required R5-R8: offline guest workflow and fresh widget",
         "steps":[count(),tap(c.reset_key),count(),
                  tap(c.increment_key,3),count(3),_step("fresh"),count(),
                  tap(c.increment_key),count(1)]}
    ]}


def render_mandatory(c,spec):
    """Use the existing bounded renderer, including its fresh-state guard."""
    import json
    from .independent_test_plan import render_plan
    body=render_plan(json.dumps(mandatory_cases(c)),spec)
    # Explicit limits are included in the sealed independent artifact, not a
    # claim that a widget lifecycle test constitutes a device or policy audit.
    return ("// R1-R4: exact visible controls, arithmetic, reset.\n"
            "// R5-R6: guest workflow in the isolated offline runner.\n"
            "// R7: fresh WIDGET lifecycle, not a cold OS process restart.\n"
            "// R8: declared controls exercised; full feature-scope review separate.\n"
            +body)

# The model selects an extra scenario and bounded parameter; it never supplies
# expected answers or executable code. All mandatory cases remain immutable.
EDGE_SCHEMA={
    "type":"object","additionalProperties":False,"required":["scenario","taps"],
    "properties":{
        "scenario":{"type":"string","enum":["reset_twice","two_reset_cycles","restart_then_reset"]},
        "taps":{"type":"integer","minimum":3,"maximum":6}}}
EDGE_INSTRUCTION=(
    "Select ONE additional bounded counter edge case only. Output JSON with "
    "exactly scenario and taps. scenario is reset_twice (change state, reset "
    "twice), two_reset_cycles (change and reset twice in separate cycles), or "
    "restart_then_reset (change, fresh widget, change and reset). taps is an "
    "integer 3..6. Do not generate expected values, code, keys or other fields. "
    "Choose a nontrivial sequence within the approved requirements."
)


def edge_case(raw,c):
    import json
    from .app_plans import _unique_object
    try:
        r=json.loads(raw,object_pairs_hook=_unique_object)
        if (not isinstance(r,dict) or set(r)!={"scenario","taps"}
                or r["scenario"] not in EDGE_SCHEMA["properties"]["scenario"]["enum"]
                or type(r["taps"]) is not int or not 3<=r["taps"]<=6):
            raise ValueError()
        n=r["taps"]
        def count(offset=0):return _step("expect",c.count_key,str(c.initial+offset))
        def add(k):return _step("tap",c.increment_key,n=k)
        reset=_step("tap",c.reset_key,n=1)
        if r["scenario"]=="reset_twice":
            steps=[count(),add(n),count(n),reset,count(),reset,count(),add(1),count(1)]
        elif r["scenario"]=="two_reset_cycles":
            steps=[count(),add(n),count(n),reset,count(),add(n-1),count(n-1),reset,count()]
        else:
            steps=[count(),add(n),count(n),_step("fresh"),count(),add(n-1),count(n-1),reset,count()]
        return {"cases":[{"name":"Supplemental "+r["scenario"],"steps":steps}]}
    except (ValueError,TypeError,KeyError,RecursionError):
        raise web.HTTPUnprocessableEntity() from None


def render_with_edge(c,spec,raw):
    import json
    from .independent_test_plan import render_plan
    base=render_mandatory(c,spec)
    # The mandatory graph already requires and asserts fresh state. For the
    # additional case only, no-persistence is not repeated in every recipe.
    extra_spec={**spec,"requirements":[r for r in spec["requirements"] if r!="No persistence"]}
    # The original spec still governs all keys. This is never a substitute
    # for the mandatory graph or exposed as an alternate verifier.
    extra=render_plan(json.dumps(edge_case(raw,c)),extra_spec)
    prefix="void main() {\n"
    if not base.endswith("}\n") or not extra.startswith(prefix) or not extra.endswith("}\n"):
        raise web.HTTPUnprocessableEntity()
    return base[:-2]+extra[len(prefix):]

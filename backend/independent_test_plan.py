"""Bounded declarative widget tests for simple key-based interaction specs.

The model can choose test actions and expected values from requirements, but
cannot provide executable Dart. The trusted renderer supplies all code and
lifecycle syntax. Unsupported complex specs keep the existing test generator.
"""
import json
import re
from aiohttp import web
from .adaptive_planning import owner_widget_keys, negative_persistence
from .app_plans import _unique_object
from .flutter_sdk_knowledge import SDK_VERSION,DART_VERSION

PLAN_SCHEMA={
    "type":"object","additionalProperties":False,"required":["cases"],
    "properties":{"cases":{"type":"array","minItems":1,"maxItems":2,
        "items":{"type":"object","additionalProperties":False,"required":["name","steps"],
            "properties":{"name":{"type":"string","minLength":1,"maxLength":80},
                "steps":{"type":"array","minItems":3,"maxItems":14,
                    "items":{"type":"object","additionalProperties":False,"required":["op","k","v","n"],
                        "properties":{"op":{"type":"string","enum":["tap","expect","absent","fresh"]},
                            "k":{"type":"string","maxLength":64},"v":{"type":"string","maxLength":120},
                            "n":{"type":"integer","minimum":0,"maximum":6}}}}}}}}}


def keys_for(spec):
    return owner_widget_keys("\n".join(spec["requirements"]+spec["acceptance"]))


def supports_spec(spec):
    text=" ".join(spec["requirements"]+spec["acceptance"])
    return (2<=len(keys_for(spec))<=12 and
        bool(re.search(r"(?i)\b(?:tap|click|press)\b|اضغط|ضغط|انقر|دوس",text)) and
        not re.search(r"(?i)\b(?:type text|enter text|text input|drag|swipe|scroll|capture|upload|download|camera|microphone)\b|إدخال نص|سحب|تمرير|كاميرا",text))


def plan_instruction(variant=0):
    return (f"Choose independent behavioral tests for target Flutter {SDK_VERSION}, Dart {DART_VERSION}. "
        "Output compact JSON ONLY: {cases:[{name,steps:[{op,k,v,n}]}]}. "
        "Every step has all four fields. tap: k=approved control key, v='', n=number of taps 1..6. "
        "expect: k=approved value key or '' for visible text, v=exact expected observable text, n=0. "
        "absent: k='', v=required absent text, n=0. fresh: k='', v='', n=0 (dispose and restart widget tree). "
        "Every case starts with app opened; never generate Dart or testWidgets. "
        "Exercise the owner-stated behaviors with concrete observations, include a genuinely additional action "
        "or boundary beyond examples, e.g. a repeatable operation more times. "
        "For explicit no persistence, change state, fresh, then verify reset to initial state. "
        "No invented controls, caps, values or features; no code, test claims, hidden-test references."
        +(" Previous plan rejected; use only approved keys and distinguish an additional independent action sequence." if variant else ""))


def _literal(value):
    # JSON string syntax is Dart-compatible except interpolation marker.
    return json.dumps(value,ensure_ascii=False).replace("$","\\$")


def render_plan(raw,spec):
    try:
        obj=json.loads(raw,object_pairs_hook=_unique_object)
        if not isinstance(obj,dict) or set(obj)!={"cases"}:raise ValueError()
        cases=obj["cases"]
        if not isinstance(cases,list) or not 1<=len(cases)<=2:raise ValueError()
        allowed=set(keys_for(spec));names=set();body=["void main() {"]
        total_taps=total_observations=0;has_fresh_check=False
        for case in cases:
            if not isinstance(case,dict) or set(case)!={"name","steps"}:raise ValueError()
            name=case["name"];steps=case["steps"]
            if not isinstance(name,str) or not 1<=len(name)<=80 or name in names or any(ord(c)<32 for c in name):raise ValueError()
            names.add(name)
            if not isinstance(steps,list) or not 3<=len(steps)<=14:raise ValueError()
            body.extend(["  testWidgets("+_literal(name)+", (tester) async {","    app.main();","    await tester.pumpAndSettle();"])
            tapped=False;fresh=False
            for step in steps:
                if not isinstance(step,dict) or set(step)!={"op","k","v","n"}:raise ValueError()
                op,k,v,n=(step[x] for x in ("op","k","v","n"))
                if not all(isinstance(x,str) for x in (op,k,v)) or type(n) is not int or not 0<=n<=6 or len(k)>64 or len(v)>120 or any(ord(c)<32 for c in k+v):raise ValueError()
                if k and k not in allowed:raise ValueError()
                if op=="tap":
                    if not k or v or n<1:raise ValueError()
                    total_taps+=n;tapped=True
                    for _ in range(n):
                        body.extend(["    await tester.tap(find.byKey(ValueKey("+_literal(k)+")));","    await tester.pumpAndSettle();"])
                elif op=="expect":
                    if not v or n:raise ValueError()
                    find="find.text("+_literal(v)+")"
                    if k:find="find.descendant(of: find.byKey(ValueKey("+_literal(k)+")), matching: "+find+", matchRoot: true)"
                    body.append("    expect("+find+", findsOneWidget);")
                    total_observations+=1
                    if fresh:has_fresh_check=True
                elif op=="absent":
                    if k or not v or n:raise ValueError()
                    body.append("    expect(find.text("+_literal(v)+"), findsNothing);")
                elif op=="fresh":
                    if k or v or n or not tapped or fresh:raise ValueError()
                    body.extend(["    await tester.pumpWidget(const SizedBox.shrink());","    await tester.pumpAndSettle();","    app.main();","    await tester.pumpAndSettle();"])
                    fresh=True
                else:raise ValueError()
            body.append("  });")
        if not 1<=total_taps<=20 or total_observations<2:raise ValueError()
        if any(negative_persistence(req) for req in spec["requirements"]) and not has_fresh_check:raise ValueError()
        body.append("}")
        return "\n".join(body)+"\n"
    except (ValueError,TypeError,KeyError,RecursionError):
        raise web.HTTPUnprocessableEntity() from None

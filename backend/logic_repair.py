"""Bounded search on a checked AST. No eval, imports or execution of repository code."""

import ast
import copy
import operator
import re
from itertools import combinations
from aiohttp import web
from .agent_tasks import checked

OPS = {
    ast.Lt: operator.lt,
    ast.LtE: operator.le,
    ast.Gt: operator.gt,
    ast.GtE: operator.ge,
    ast.Eq: operator.eq,
    ast.NotEq: operator.ne,
}
MATH = {
    ast.Add: operator.add,
    ast.Sub: operator.sub,
    ast.Mult: operator.mul,
    ast.FloorDiv: operator.floordiv,
    ast.Mod: operator.mod,
}


def require(ok):
    if not ok:
        raise web.HTTPUnprocessableEntity()


def interpret(node, env):
    if isinstance(node, ast.Constant):
        value = node.value
    elif isinstance(node, ast.Name):
        value = env[node.id]
    elif isinstance(node, ast.UnaryOp):
        n = interpret(node.operand, env)
        value = not n if isinstance(node.op, ast.Not) else -n
    elif isinstance(node, ast.Compare):
        left = interpret(node.left, env)
        for op, expr in zip(node.ops, node.comparators):
            right = interpret(expr, env)
            value = OPS[type(op)](left, right)
            if not value:
                break
            left = right
    elif isinstance(node, ast.BinOp):
        value = MATH[type(node.op)](interpret(node.left, env), interpret(node.right, env))
    elif isinstance(node, ast.BoolOp):
        for child in node.values:
            value = interpret(child, env)
            if bool(value) == isinstance(node.op, ast.Or):
                break
    elif isinstance(node, ast.IfExp):
        value = interpret(node.body if interpret(node.test, env) else node.orelse, env)
    else:
        raise web.HTTPUnprocessableEntity()
    require(type(value) in (bool, int) and abs(value) <= 10**12)
    return value


def run(body, env):
    for node in body:
        if isinstance(node, ast.Return):
            return interpret(node.value, env)
        if isinstance(node, ast.Assign):
            env[node.targets[0].id] = interpret(node.value, env)
        else:
            value = run(node.body if interpret(node.test, env) else node.orelse, env)
            if value is not None:
                return value


def _definitions(body, known):
    """Keep only names defined on every path that reaches the next statement."""
    known = set(known)
    for stmt in body:
        expr = stmt.test if isinstance(stmt, ast.If) else stmt.value
        require(expr is not None)
        require(all(n.id in known for n in ast.walk(expr) if isinstance(n, ast.Name)))
        if isinstance(stmt, ast.Assign):
            known.add(stmt.targets[0].id)
        elif isinstance(stmt, ast.Return):
            return None
        else:
            paths = [_definitions(branch, known) for branch in (stmt.body, stmt.orelse)]
            live = [path for path in paths if path is not None]
            if not live:
                return None
            known = set.intersection(*live)
    return known


def parse(source):
    try:
        tree = ast.parse(source)
        compile(tree, "<logic>", "exec", dont_inherit=True)
    except (SyntaxError, ValueError, RecursionError):
        raise web.HTTPUnprocessableEntity()
    require(len(tree.body) == 1 and isinstance(tree.body[0], ast.FunctionDef))
    f = tree.body[0]
    args = f.args
    require(
        not (
            f.decorator_list
            or args.defaults
            or args.kwonlyargs
            or args.vararg
            or args.kwarg
            or args.posonlyargs
        )
        and 1 <= len(args.args) <= 4
        and len(list(ast.walk(f))) <= 100
    )
    # Reject unsafe syntax in every branch, including unreachable code and annotations.
    edits = []
    for idx, node in enumerate(ast.walk(f)):
        require(
            isinstance(
                node,
                (
                    ast.FunctionDef,
                    ast.arguments,
                    ast.arg,
                    ast.Return,
                    ast.Assign,
                    ast.If,
                    ast.IfExp,
                    ast.Name,
                    ast.Load,
                    ast.Store,
                    ast.Constant,
                    ast.Compare,
                    ast.BinOp,
                    ast.BoolOp,
                    ast.UnaryOp,
                    ast.Not,
                    ast.USub,
                    ast.And,
                    ast.Or,
                    *OPS,
                    *MATH,
                ),
            )
        )
        if isinstance(node, ast.FunctionDef):
            require(node is f)
        if isinstance(node, ast.Constant):
            require(type(node.value) in (bool, int) and abs(node.value) <= 10**12)
        if isinstance(node, ast.Assign):
            require(len(node.targets) == 1 and isinstance(node.targets[0], ast.Name))
        if isinstance(node, ast.Compare):
            for slot, op in enumerate(node.ops):
                edits.extend((idx, slot, kind) for kind in OPS if type(op) != kind)
        if isinstance(node, ast.BinOp):
            edits.extend((idx, None, kind) for kind in MATH if type(node.op) != kind)
        if isinstance(node, ast.BoolOp):
            replacement = ast.And if isinstance(node.op, ast.Or) else ast.Or
            edits.extend((idx, slot, replacement) for slot in range(len(node.values) - 1))
    for annotation in [f.returns, *(arg.annotation for arg in args.args)]:
        require(annotation is None or (isinstance(annotation, ast.Name) and annotation.id in {"int", "bool"}))
    require(_definitions(f.body, {arg.arg for arg in args.args}) is None)
    return f, edits


def guarded_dart(source, examples):
    # Only integer comparisons and a single integer operation per arm. No eval or Dart execution.
    ident = r"[a-zA-Z_]\w*"
    operand = rf"(?:{ident}|-?(?:0|[1-9][0-9]{{0,8}}))"
    value = rf"{operand}(?:\s*[+*-]\s*{operand})?"
    compare = rf"{operand}\s*(?:<=|>=|==|!=|<|>)\s*{operand}"
    pattern = (
        rf"\s*int\s+{ident}\s*\(\s*(int\s+{ident}(?:\s*,\s*int\s+{ident}){{0,3}})\s*\)\s*\{{"
        rf"\s*if\s*\(\s*({compare}(?:\s*(?:&&|\|\|)\s*{compare})?)\s*\)"
        rf"\s*(\{{)?\s*return\s+({value})\s*;\s*(?(3)\}})\s*"
        rf"(?:(?:else\b)\s*(\{{)?\s*)?return\s+({value})\s*;\s*(?(5)\}})\s*\}}\s*"
    )
    match = re.fullmatch(pattern, source)
    require(match and "--" not in source and "++" not in source)
    names = [a.split()[1] for a in match[1].split(",")]
    require(all(isinstance(r, list) and len(r) == len(names) + 1 and type(r[-1]) is int for r in examples))
    for i in (2, 4, 6):
        require(set(re.findall(ident, match[i])) <= set(names))

    def normalized(text):
        return " ".join(text.replace("&&", " and ").replace("||", " or ").split())

    proxy = (f"def predicate({','.join(names)}):\n    if {normalized(match[2])}:\n"
             f"        return {normalized(match[4])}\n    return {normalized(match[6])}")
    result = repair(proxy, examples, dart_math=True)
    lines = result["source"].splitlines()
    # Patch operators only. Keep original line endings, braces and indentation.
    for idx, fixed in [(6, lines[3].strip()[7:]), (4, lines[2].strip()[7:]), (2, lines[1].strip()[3:-1])]:
        original = match[idx]
        if fixed == normalized(original):
            continue
        if idx == 2:
            ops = r"<=|>=|==|!=|<|>|&&|\|\|"
            fixed = fixed.replace(" and ", " && ").replace(" or ", " || ")
            tokens = re.findall(ops, fixed)
            require(len(tokens) == len(re.findall(ops, original)))
            changes = iter(tokens)
            updated = re.sub(ops, lambda _: next(changes), original)
        else:
            binary = rf"{operand}\s*([+*-])\s*{operand}"
            old, new = re.fullmatch(binary, original), re.fullmatch(binary, fixed)
            require(old and new)
            updated = original[:old.start(1)] + new[1] + original[old.end(1):]
            require("--" not in updated and "++" not in updated)
        require(re.sub(r"\s+", "", updated) == re.sub(r"\s+", "", fixed))
        source = source[:match.start(idx)] + updated + source[match.end(idx):]
    result["source"] = source
    return result


def repair(source, examples, *, dart_math=False):
    checked(source)
    require(isinstance(examples, list) and 3 <= len(examples) <= 64)
    if source.lstrip().startswith("int "):
        return guarded_dart(source, examples)
    ident = r"[a-zA-Z_][a-zA-Z_0-9]*"
    operand = rf"(?:{ident}|-?(?:0|[1-9][0-9]{{0,9}}))"
    comparison = rf"{ident}\s*(?:<=|>=|==|!=|<|>)\s*{operand}"
    dart = re.fullmatch(
        rf"\s*bool\s+{ident}\s*\(\s*(int\s+{ident}(?:\s*,\s*int\s+{ident}){{0,3}})\s*\)"
        r"\s*(?:(=>)|\{\s*return\s+)\s*"
        rf"({comparison}(?:\s*(?:&&|\|\|)\s*{comparison})?)"
        r"\s*;\s*(?(2)|\})\s*",
        source,
    )
    if dart:
        params = [arg.split()[1] for arg in dart[1].split(",")]
        require(len(set(params)) == len(params))
        require(set(re.findall(ident, dart[3])) <= set(params))
        require(all(isinstance(row, list) and len(row) == len(params) + 1
                    and type(row[-1]) is bool for row in examples))
        proxy = "def predicate(" + ",".join(params) + "):\n    return "
        expr = " ".join(dart[3].replace("&&", " and ").replace("||", " or ").split())
        result = repair(proxy + expr, examples)
        fixed = result["source"][len(proxy) :].replace(" and ", " && ").replace(" or ", " || ")
        result["source"] = source[: dart.start(3)] + fixed + source[dart.end(3) :]
        return result
    f, edits = parse(source)
    if dart_math:
        edits = [(i, slot, op) for i, slot, op in edits if op not in (ast.Mod, ast.FloorDiv)]
    names = [a.arg for a in f.args.args]
    cases = {}
    for row in examples:
        require(
            isinstance(row, list)
            and len(row) == len(names) + 1
            and all(type(n) is int and abs(n) <= 10**9 for n in row[:-1])
            and type(row[-1]) in (bool, int)
            and tuple(row[:-1]) not in cases
        )
        cases[tuple(row[:-1])] = row[-1]

    def errors(candidate):
        count = 0
        for values, want in cases.items():
            try:
                actual = run(candidate.body, dict(zip(names, values)))
                count += type(actual) != type(want) or actual != want
            except (KeyError, ZeroDivisionError, web.HTTPUnprocessableEntity):
                count += 1
        return count

    before = errors(f)
    require(before)
    attempts = 0
    nodes = list(ast.walk(f))
    # Replace only affected outer expressions, preserving the rest byte for byte.
    roots = []
    for statement in nodes:
        if isinstance(statement, (ast.Return, ast.Assign, ast.If)):
            root = statement.test if isinstance(statement, ast.If) else statement.value
            require(root is not None)
            roots.append((nodes.index(root), set(ast.walk(root))))
    raw = source.encode()
    offsets = [0]
    for line in raw.splitlines(keepends=True):
        offsets.append(offsets[-1] + len(line))
    for size in (1, 2):
        solutions = set()
        for group in combinations(edits, size):
            if len({(i, slot) for i, slot, _ in group}) < size:
                continue
            attempts += 1
            require(attempts <= 256)
            trial = copy.deepcopy(f)
            changed = list(ast.walk(trial))
            joins = {}
            for i, slot, kind in group:
                if isinstance(changed[i], ast.Compare):
                    changed[i].ops[slot] = kind()
                elif isinstance(changed[i], ast.BoolOp):
                    joins.setdefault(i, [type(changed[i].op)] * (len(changed[i].values) - 1))[slot] = kind
                else:
                    changed[i].op = kind()
            # Each connector costs one edit. Python binds AND more tightly than OR.
            for i, operators in joins.items():
                node = changed[i]
                terms = [[node.values[0]]]
                for op, value in zip(operators, node.values[1:]):
                    if op is ast.Or:
                        terms.append([])
                    terms[-1].append(value)
                if len(terms) == 1:
                    node.op = ast.And()
                else:
                    node.op = ast.Or()
                    node.values = [part[0] if len(part) == 1 else ast.BoolOp(op=ast.And(), values=part)
                                   for part in terms]
            if errors(trial):
                continue
            replacements = []
            for index, children in roots:
                if not any(nodes[i] in children for i, _, _ in group):
                    continue
                e = nodes[index]
                start = offsets[e.lineno - 1] + e.col_offset
                end = offsets[e.end_lineno - 1] + e.end_col_offset
                require(b"#" not in raw[start:end])
                replacements.append((start, end, ast.unparse(changed[index]).encode()))
            out = raw
            for start, end, text in sorted(replacements, reverse=True):
                out = out[:start] + text + out[end:]
            result = out.decode()
            require(errors(parse(result)[0]) == 0)
            solutions.add(result)
            require(len(solutions) == 1)
        if solutions:
            return dict(
                source=solutions.pop(),
                before=before,
                after=0,
                cases=len(cases),
                attempts=attempts,
                edits=size,
            )
    raise web.HTTPUnprocessableEntity()

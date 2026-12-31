"""Opt-in, bounded Python repair previews. No execution outside a system sandbox.

The engine accepts only administrator-pinned source, user-selected immutable tests
and complete replacement text. It never writes to the pinned repository or applies
a candidate to AgentTasks/SQLite/Git. Arbitrary Python is not a security boundary:
production execution is allowed only inside a fail-closed Linux bubblewrap runner.
"""
import ast
from collections import Counter
import asyncio
import difflib
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import tempfile

from .agent_review import _test

MAX_FILES = 5
MAX_TESTS = 12
MAX_LINES = 150
MAX_BYTES = 24_000
MAX_TOTAL = 96_000

# Refuse sensitive material rather than send it to the model, report or diff.
SENSITIVE = re.compile(
    r"(?i)(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|"
    r"sk-[A-Za-z0-9_-]{16,}|AIza[A-Za-z0-9_-]{20,}|"
    r"-----BEGIN [^\n]*PRIVATE KEY-----|https?://[^/\s:@]+:[^/\s@]+@|"
    r"(?:authorization|cookie|set-cookie|api[_-]?key|access[_-]?token|password)"
    r"\s*['\"]?\s*[:=]\s*['\"]?[^\s'\"]{8,})"
)

class Blocked(Exception):
    def __init__(self, code):
        self.code = code
        super().__init__(code)

def safe_path(path):
    if not isinstance(path, str) or not re.fullmatch(
            r"[A-Za-z_][A-Za-z0-9_]*(?:/[A-Za-z_][A-Za-z0-9_]*)*\.py", path):
        return False
    return not re.search(r"(?i)(^|/)(secrets?|credentials?|tokens?|private_key)([./_]|$)", path)

def validate_selection(sources, tests, verification_tests=None):
    independent = [] if verification_tests is None else verification_tests
    if not isinstance(independent, list):
        raise Blocked("invalid_selection")
    if (not isinstance(sources, list) or not isinstance(tests, list)
            or not 1 <= len(sources) <= MAX_FILES or not 1 <= len(tests) <= MAX_TESTS
            or len(tests) + len(independent) > MAX_TESTS
            or not all(safe_path(p) for p in sources + tests + independent)
            or len(set(sources + tests + independent)) != len(sources + tests + independent)
            or any(_test(p) for p in sources) or any(not _test(p) or
                not Path(p).name.startswith("test_") for p in tests + independent)):
        raise Blocked("invalid_selection")

def checked_text(text):
    try:
        size = len(text.encode()) if isinstance(text, str) else MAX_BYTES + 1
    except UnicodeError:
        raise Blocked("unsafe_content") from None
    if (not isinstance(text, str) or size > MAX_BYTES or
            re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\u202a-\u202e\u2066-\u2069]", text)
            or SENSITIVE.search(text)):
        raise Blocked("unsafe_content")
    return text

def _normal_test_fingerprint(text):
    """Cheap, conservative duplicate-module screen; not semantic equivalence.

    Compare structure, keeping imported symbols, attributes, literals, operators,
    assertion arguments and execution order. Ignore only presentation changes and
    simple unreferenced declaration/local names. Never execute test source.
    """
    try:
        tree = ast.parse(text)
        # ast.parse alone accepts some structurally invalid Python (e.g. a
        # module-level return). Validate before discarding cosmetic information.
        compile(tree, "<test-selection>", "exec", dont_inherit=True)
        referenced = {n.id for n in ast.walk(tree) if isinstance(n, ast.Name)}
        referenced.update(n.attr for n in ast.walk(tree) if isinstance(n, ast.Attribute))
        referenced.update(n.value for n in ast.walk(tree)
                          if isinstance(n, ast.Constant) and isinstance(n.value, str))

        def strip_docstring(node):
            if (node.body and isinstance(node.body[0], ast.Expr)
                    and isinstance(node.body[0].value, ast.Constant)
                    and isinstance(node.body[0].value.value, str)):
                del node.body[0]

        class LocalNames(ast.NodeTransformer):
            def __init__(self, names):
                self.names = names

            def visit_Name(self, node):
                node.id = self.names.get(node.id, node.id)
                return node

            def visit_arg(self, node):
                node.arg = self.names.get(node.arg, node.arg)
                return node

        class Cosmetic(ast.NodeTransformer):
            def __init__(self):
                self.declarations = Counter()

            def visit_Module(self, node):
                strip_docstring(node)
                return self.generic_visit(node)

            def visit_ClassDef(self, node):
                strip_docstring(node)
                # Unittest case class names can be cosmetic when not otherwise
                # referenced. Preserve names of classes used in actual logic.
                if (node.name not in referenced and not node.decorator_list
                        and not node.keywords
                        and any((isinstance(b, ast.Name) and b.id == "TestCase") or
                                (isinstance(b, ast.Attribute) and b.attr == "TestCase")
                                for b in node.bases)):
                    i = self.declarations["case"]
                    self.declarations["case"] += 1
                    node.name = f"<case-{i}>"
                return self.generic_visit(node)

            def visit_FunctionDef(self, node):
                strip_docstring(node)
                is_test = (node.name.startswith("test_") and node.name not in referenced
                           and not node.decorator_list)
                if is_test:
                    i = self.declarations["test"]
                    self.declarations["test"] += 1
                    node.name = f"<test-{i}>"
                    # Only simple, lexically local names are safe to abstract.
                    # Leave nested scopes, import bindings, dynamic lookup and
                    # keyword-sensitive named parameters untouched.
                    body_nodes = [n for stmt in node.body for n in ast.walk(stmt)]
                    complex_scope = (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef,
                                     ast.Lambda, ast.Global, ast.Nonlocal, ast.Import,
                                     ast.ImportFrom, ast.comprehension, ast.ExceptHandler,
                                     ast.Match, ast.NamedExpr)
                    reflective = {"locals", "globals", "vars", "eval", "exec",
                                  "getattr", "setattr", "delattr", "dir"}
                    if not any(isinstance(n, complex_scope) or
                               (isinstance(n, ast.Name) and n.id in reflective) or
                               (isinstance(n, ast.Attribute) and n.attr.startswith("__"))
                               for n in body_nodes):
                        args = node.args
                        params = [a.arg for a in args.posonlyargs + args.args + args.kwonlyargs]
                        if args.vararg:
                            params.append(args.vararg.arg)
                        if args.kwarg:
                            params.append(args.kwarg.arg)
                        names = {}
                        if (len(params) == 1 and len(args.posonlyargs + args.args) == 1
                                and not args.defaults and not args.kw_defaults):
                            names[params[0]] = "<receiver>"
                        string_refs = {n.value for n in body_nodes
                                       if isinstance(n, ast.Constant) and isinstance(n.value, str)}
                        for n in body_nodes:
                            if (isinstance(n, ast.Name) and isinstance(n.ctx, ast.Store)
                                    and n.id not in params and n.id not in string_refs
                                    and n.id not in names):
                                names[n.id] = f"<local-{len(names)}>"
                        local = LocalNames(names)
                        for arg in args.posonlyargs + args.args:
                            local.visit(arg)
                        node.body = [local.visit(stmt) for stmt in node.body]
                return self.generic_visit(node)

            visit_AsyncFunctionDef = visit_FunctionDef

        normalized = Cosmetic().visit(tree)
        return hashlib.sha256(ast.dump(normalized, include_attributes=False).encode()).digest()
    except (SyntaxError, ValueError, RecursionError, UnicodeError):
        raise Blocked("invalid_selection") from None


def _imports(tree):
    return sorted(ast.dump(n, include_attributes=False) for n in ast.walk(tree)
                  if isinstance(n, (ast.Import, ast.ImportFrom)))

def _risky(tree):
    # A conservative patch guard, not a substitute for sandboxing and review.
    names = {"exec", "eval", "compile", "__import__", "open", "getattr", "setattr",
             "globals", "locals", "vars", "breakpoint", "exit", "quit"}
    return sorted(ast.dump(n, include_attributes=False) for n in ast.walk(tree)
                  if (isinstance(n, ast.Name) and (n.id in names or n.id.startswith("__"))) or
                  (isinstance(n, ast.Attribute) and n.attr.startswith("__")))

def _fixed_shapes(tree):
    """Conservative syntax guard for newly introduced test-shaped data/branches.

    Scope + multiplicity prevent moving old constants into newly edited functions.
    Reject literal containers whose values can encode known outputs, or exact-input
    branches (even with indirect returns). Arithmetic coefficients remain allowed.
    Holdout verification is still essential; this cannot prove general correctness.
    """
    counts = Counter()
    def fixed(node):
        return isinstance(node, ast.Constant) or (
            isinstance(node, (ast.Tuple, ast.List, ast.Set, ast.Dict, ast.UnaryOp)) and
            all(isinstance(n, (ast.Constant, ast.Tuple, ast.List, ast.Set, ast.Dict,
                               ast.UnaryOp, ast.Load, ast.USub, ast.UAdd))
                for n in ast.walk(node)))
    def visit(node, scope=()):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            scope += (node.name,)
        shape = None
        if isinstance(node, (ast.Dict, ast.List, ast.Tuple, ast.Set)) and fixed(node):
            shape = node
        elif isinstance(node, ast.Return) and node.value is not None and fixed(node.value):
            shape = node
        elif isinstance(node, ast.Compare):
            operands = [node.left, *node.comparators]
            if any(isinstance(op, (ast.Eq, ast.NotEq, ast.In, ast.NotIn, ast.Is, ast.IsNot))
                   for op in node.ops) and any(fixed(x) for x in operands):
                shape = node
        elif isinstance(node, ast.match_case) and any(isinstance(n, (ast.MatchValue, ast.MatchSingleton))
                                                     for n in ast.walk(node.pattern)):
            shape = node.pattern
        if shape is not None:
            counts[scope, ast.dump(shape, include_attributes=False)] += 1
        for child in ast.iter_child_nodes(node):
            visit(child, scope)
    visit(tree)
    return counts


def candidate_diff(original, changes, editable):
    if not isinstance(changes, dict) or not changes or not set(changes) <= set(editable):
        raise Blocked("invalid_patch")
    lines = 0
    diffs = {}
    for path, text in changes.items():
        checked_text(text)
        before = original[path]
        if text == before or not text.strip():
            raise Blocked("empty_or_deleted_file")
        try:
            old, new = ast.parse(before), ast.parse(text)
            compile(new, "<proposal>", "exec", dont_inherit=True)
        except (SyntaxError, ValueError, RecursionError):
            raise Blocked("invalid_syntax") from None
        if _imports(old) != _imports(new) or _risky(old) != _risky(new):
            raise Blocked("unsafe_patch")
        # Do not add code that detects test environments or rewrites assertions.
        before_asserts = [ast.dump(n) for n in ast.walk(old) if isinstance(n, ast.Assert)]
        after_asserts = [ast.dump(n) for n in ast.walk(new) if isinstance(n, ast.Assert)]
        if before_asserts != after_asserts:
            raise Blocked("assertion_changes")
        if _fixed_shapes(new) - _fixed_shapes(old):
            raise Blocked("test_specific_patch")
        added_names = {n.id for n in ast.walk(new) if isinstance(n, ast.Name)} - {
            n.id for n in ast.walk(old) if isinstance(n, ast.Name)}
        if any("test" in n.casefold() for n in added_names):
            raise Blocked("test_specific_patch")
        delta = list(difflib.unified_diff(before.splitlines(keepends=True),
                    text.splitlines(keepends=True), fromfile="a/" + path, tofile="b/" + path))
        # +/- headers are not changed lines.
        lines += sum(row.startswith(("+", "-")) for row in delta[2:])
        if lines > MAX_LINES:
            raise Blocked("patch_limit")
        diffs[path] = "".join(row if row.endswith("\n") else row+"\n\\ No newline at end of file\n"
                              for row in delta)
    return diffs, lines

# Source code runs only in a Linux sandbox in production. Trusted fixture lab
# uses the same harness directly, not an injectable production option.
HARNESS = r"""
import io, json, os, sys, unittest
from pathlib import Path
root = Path(sys.argv[1]).resolve()
modules = sys.argv[2:]
sys.path.insert(0, str(root))
loader = unittest.TestLoader()
suite = loader.loadTestsFromNames(modules)
def ids(suite):
    for test in suite:
        if isinstance(test, unittest.TestSuite):
            yield from ids(test)
        else:
            yield test.id()
names = list(ids(suite))
result = unittest.TextTestRunner(stream=io.StringIO(), verbosity=0).run(suite)
# Never print exception text, model output, environment, names or logs. Test
# IDs are hashed by the outer process and never included in the returned report.
locations = []
def add(tb):
    # unittest result stores formatted tracebacks; retain only pinned paths and lines.
    import re
    for name, line in re.findall(r'File "([^"]+)", line ([0-9]+)', tb):
        try:
            relative = str(Path(name).resolve().relative_to(root))
        except (ValueError, OSError):
            continue
        entry = [relative, int(line)]
        if len(locations) < 12 and entry not in locations:
            locations.append(entry)
for test, error in result.errors + result.failures:
    add(error)
print(json.dumps(dict(tests=result.testsRun, failures=len(result.failures),
      errors=len(result.errors), skipped=len(result.skipped),
      unexpected=len(result.unexpectedSuccesses), expected=len(result.expectedFailures),
      loaderErrors=len(loader.errors), names=names, locations=locations)))
"""
def _materialize(root, files):
    for path, text in files.items():
        dest = root / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(text, encoding="utf-8")

class SandboxRunner:
    """No configurable executable arguments, shell, host HOME, Git or network."""
    def __init__(self):
        self.python = Path("/usr/bin/python3")
        self.bwrap = Path("/usr/bin/bwrap")
        self.prlimit = Path("/usr/bin/prlimit")

    def command(self, root, harness, tests):
        if not all(p.is_file() and os.access(p, os.X_OK) for p in
                   (self.python, self.bwrap, self.prlimit)):
            raise Blocked("sandbox_unavailable")
        args = [str(self.prlimit), "--cpu=6", "--as=536870912", "--fsize=1048576",
                "--nofile=64", "--nproc=64", "--core=0", "--", str(self.bwrap),
                "--unshare-all", "--disable-userns", "--die-with-parent",
                "--cap-drop", "ALL", "--clearenv", "--proc", "/proc",
                "--dev", "/dev", "--tmpfs", "/tmp", "--dir", "/usr/bin",
                "--ro-bind", str(self.python.resolve()), "/usr/bin/python3",
                "--ro-bind", "/usr/lib", "/usr/lib",
                "--ro-bind-try", "/lib", "/lib", "--ro-bind-try", "/lib64", "/lib64",
                "--ro-bind", str(root), "/work", "--ro-bind", str(harness), "/runner.py",
                "--setenv", "HOME", "/tmp", "--setenv", "TMPDIR", "/tmp",
                "--setenv", "LANG", "C.UTF-8", "--chdir", "/work", "--",
                "/usr/bin/python3", "-I", "-S", "-B", "/runner.py", "/work"]
        return args + [_module(p) for p in tests]

    async def run(self, root, tests):
        # Runner script and test source are not writable inside the sandbox.
        harness = root.parent / "runner.py"
        harness.write_text(HARNESS, encoding="utf-8")
        return await _process(self.command(root, harness, tests), root, timeout=8)

def _module(path):
    return path[:-3].replace("/", ".")

async def _process(command, cwd, timeout):
    # The sole production entry command is above. Discard stderr outright and
    # bound stdout. No inherited credentials, proxy, HOME, PYTHONPATH or .env.
    try:
        proc = await asyncio.create_subprocess_exec(
            *command, cwd=cwd, env={"PATH": os.defpath, "LANG": "C.UTF-8"},
            stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL, start_new_session=True)
    except OSError:
        raise Blocked("sandbox_unavailable") from None
    try:
        async with asyncio.timeout(timeout):
            data = bytearray()
            while block := await proc.stdout.read(4096):
                data.extend(block)
                if len(data) > 32768:
                    raise Blocked("test_output_limit")
            code = await proc.wait()
        if code:
            raise Blocked("runner_unavailable")
        try:
            result = json.loads(data)
        except (ValueError, UnicodeError):
            raise Blocked("invalid_test_result") from None
        return result
    except TimeoutError:
        raise Blocked("test_timeout") from None
    finally:
        # No waiting on indefinitely inherited stdout; kill the whole sandbox
        # group, including children even when the leader already exited.
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        await proc.wait()

def _validated_result(data, paths):
    number_keys = ("tests", "failures", "errors", "skipped", "unexpected", "expected", "loaderErrors")
    if (not isinstance(data, dict) or any(type(data.get(k)) is not int or
            not 0 <= data[k] <= 256 for k in number_keys) or not isinstance(data.get("names"), list)
            or len(data["names"]) != data["tests"] or not data["tests"] or
            any(not isinstance(n, str) or len(n) > 512 for n in data["names"]) or
            not isinstance(data.get("locations"), list) or len(data["locations"]) > 12 or
            data["failures"] + data["errors"] + data["skipped"] + data["unexpected"] + data["expected"]
            > data["tests"]):
        raise Blocked("invalid_test_result")
    locations = []
    for item in data["locations"]:
        if (isinstance(item, list) and len(item) == 2 and isinstance(item[0], str)
                and item[0] in paths and type(item[1]) is int and 1 <= item[1] <= 100000):
            locations.append(item)
    return dict(**{k: data[k] for k in number_keys},
                fingerprint=hashlib.sha256(json.dumps(sorted(data["names"])).encode()).hexdigest(),
                locations=locations)

def _summary(result, *, independent=False):
    return {k: v for k, v in result.items()
            if k != "fingerprint" and (not independent or k != "locations")}

async def repair_snapshot(files, sources, tests, propose, *, runner=None, max_attempts=3, verification_tests=None):
    """Return a report and candidate diff only; all temporary files are deleted."""
    report = dict(status="blocked", attempts=[], baseline=None, reason=None, diff={})
    try:
        # Legacy injected fixture runners may exercise the selected-test-only
        # helper. Production always requires a separate holdout set, even for
        # older wire clients. No production caller can supply a runner.
        independent = [] if verification_tests is None else verification_tests
        validate_selection(sources, tests, independent)
        if not independent and (runner is None or verification_tests is not None):
            raise Blocked("independent_verification_required")
        if not isinstance(files, dict) or set(files) != set(sources + tests + independent) or type(max_attempts) is not int or not 1 <= max_attempts <= 3:
            raise Blocked("invalid_selection")
        if sum(len(checked_text(v).encode()) for v in files.values()) > MAX_TOTAL:
            raise Blocked("snapshot_limit")
        if independent:
            selected_fingerprints = {_normal_test_fingerprint(files[p]) for p in tests}
            hidden_fingerprints = {_normal_test_fingerprint(files[p]) for p in independent}
            if selected_fingerprints & hidden_fingerprints:
                raise Blocked("independent_duplicate_tests")
        runner = runner or SandboxRunner()
        with tempfile.TemporaryDirectory(prefix="super-isolated-repair-") as tmp:
            root = Path(tmp)
            baseline = root / "baseline"
            baseline.mkdir()
            selected_files = {p: files[p] for p in sources + tests}
            _materialize(baseline, selected_files)
            initial = _validated_result(await runner.run(baseline, tests), selected_files)
            report["baseline"] = _summary(initial)
            # An import/setup failure, skipped or expected-failure baseline is
            # not proof of a reproducible behavioral bug in the selected test.
            if not (initial["failures"] or initial["errors"]) or initial["loaderErrors"] or initial["skipped"] or initial["expected"] or initial["unexpected"]:
                raise Blocked("baseline_not_reproduced")
            # Explicit test injection of a real runner can exercise the old
            # sandbox availability probe, but can never reach the model without
            # independent verification.
            if not independent and isinstance(runner, SandboxRunner):
                raise Blocked("independent_verification_required")
            holdout_initial = None
            if independent:
                # A different directory and process: generator context and
                # selected-test execution never contain verification files.
                verification_files = {p: files[p] for p in sources + independent}
                holdout = root / "independent-baseline"
                holdout.mkdir()
                _materialize(holdout, verification_files)
                holdout_initial = _validated_result(
                    await runner.run(holdout, independent), verification_files)
                report["verificationBaseline"] = _summary(holdout_initial, independent=True)
                if any(holdout_initial[k] for k in ("loaderErrors", "skipped", "expected", "unexpected")):
                    raise Blocked("independent_baseline_invalid")
            prior = set()
            state = initial
            for attempt in range(1, max_attempts + 1):
                row = dict(attempt=attempt)
                report["attempts"].append(row)
                try:
                    changes = await propose({p: files[p] for p in sources}, {p: files[p] for p in tests}, _summary(state))
                    diffs, lines = candidate_diff(files, changes, sources)
                    mark = hashlib.sha256(json.dumps(changes, sort_keys=True).encode()).hexdigest()
                    if mark in prior:
                        raise Blocked("repeated_patch")
                    prior.add(mark)
                    # A fresh isolated copy each time; immutable tests never
                    # pass through the proposal or patch mechanism.
                    trial = root / f"trial-{attempt}"
                    trial.mkdir()
                    _materialize(trial, {**selected_files, **changes})
                    state = _validated_result(await runner.run(trial, tests), selected_files)
                    row.update(result=_summary(state), changedLines=lines)
                    if state["fingerprint"] != initial["fingerprint"]:
                        raise Blocked("test_set_changed")
                    if not any(state[k] for k in ("failures","errors","skipped","unexpected","expected","loaderErrors")):
                        if holdout_initial is not None:
                            holdout = root / f"independent-trial-{attempt}"
                            holdout.mkdir()
                            _materialize(holdout, {**verification_files, **changes})
                            independent_result = _validated_result(
                                await runner.run(holdout, independent), verification_files)
                            row["verification"] = _summary(independent_result, independent=True)
                            if independent_result["fingerprint"] != holdout_initial["fingerprint"]:
                                raise Blocked("independent_test_set_changed")
                            if any(independent_result[k] for k in ("failures", "errors", "skipped",
                                                                "unexpected", "expected", "loaderErrors")):
                                # Do not reveal holdout outcomes to the generator
                                # by allowing another attempt; rollback now.
                                raise Blocked("independent_verification_failed")
                        report.update(status="review", reason=None, diff=diffs,
                                      independentlyVerified=holdout_initial is not None)
                        return report
                    row["reason"] = "tests_failed"
                except Blocked as exc:
                    row["reason"] = exc.code
                    # Never continue on unsafe scope, sandbox or test failures.
                    if exc.code != "invalid_syntax":
                        raise
            raise Blocked("attempt_limit")
    except Blocked as exc:
        report["reason"] = exc.code
        return report

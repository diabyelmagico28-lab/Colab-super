"""Fixture transport tests; these never contact GitHub."""
import base64
from datetime import datetime, timezone
import unittest
from urllib.parse import urlsplit, parse_qs, unquote

if __package__:
    from .github_live_lab import Config, Lab, LabFailure, PRIMARY, WORKFLOW_CONTENT, WORKFLOW_NAME, main, redact
else:
    from github_live_lab import Config, Lab, LabFailure, PRIMARY, WORKFLOW_CONTENT, WORKFLOW_NAME, main, redact

NOW = datetime(2026, 12, 31, 15, 0, tzinfo=timezone.utc)
RAND = "d" * 16
LAB = "testowner/existing-private-lab"
BASE_SHA = "a" * 40
NEW_SHA = "b" * 40


class Fixture:
    def __init__(self, *, preexisting=True, workflow="none", same_id=False,
                 private=True, put_fault=None, cleanup_fault=False, workflow_denied=False, modern_dispatch=False):
        self.repo = LAB if preexisting else None
        self.exists = preexisting
        self.same_id = same_id
        self.private = private
        self.workflow = workflow
        self.put_fault = put_fault
        self.cleanup_fault = cleanup_fault
        self.workflow_denied = workflow_denied
        self.modern_dispatch = modern_dispatch
        self.calls = []
        self.branch = None
        self.head = BASE_SHA
        self.file = None
        self.content = None
        self.dispatched = False
        self.repo_deleted = False

    def info(self):
        return {"full_name": self.repo, "id": 1 if self.same_id else 2,
                "private": self.private, "archived": False, "fork": False, "default_branch": "main"}

    def request(self, method, raw_path, body=None):
        self.calls.append((method, raw_path, body))
        parsed = urlsplit(raw_path)
        path = unquote(parsed.path)
        query = parse_qs(parsed.query)
        if method == "GET" and path.lower() == ("/repos/" + PRIMARY).lower():
            return 200, {"full_name": PRIMARY, "id": 1}
        if method == "GET" and path == "/user":
            return 200, {"login": "testowner"}
        if method == "POST" and path == "/user/repos":
            assert not self.exists and body["private"] is True and body["auto_init"] is True
            self.repo = "testowner/" + body["name"]
            self.exists = True
            return 201, self.info()
        base = "/repos/" + (self.repo or "unused/unused")
        if not self.exists or not path.startswith(base):
            if method == "GET":
                return 404, None
            raise AssertionError("fixture unexpected target")
        suffix = path[len(base):]
        if not suffix:
            if method == "GET":
                return 200, self.info()
            if method == "DELETE":
                assert self.branch is None
                self.exists = False
                self.repo_deleted = True
                return 204, None
        if suffix == "/git/ref/heads/main" and method == "GET":
            return 200, {"ref": "refs/heads/main", "object": {"sha": BASE_SHA}}
        if suffix.startswith("/git/ref/heads/") and method == "GET":
            name = suffix.removeprefix("/git/ref/heads/")
            if self.branch == name:
                return 200, {"ref": "refs/heads/" + name, "object": {"sha": self.head}}
            return 404, None
        if suffix == "/git/refs" and method == "POST":
            assert body["sha"] == BASE_SHA
            self.branch = body["ref"].removeprefix("refs/heads/")
            assert self.branch not in ("main", "master")
            return 201, {"ref": body["ref"], "object": {"sha": BASE_SHA}}
        if suffix.startswith("/git/refs/heads/") and method == "DELETE":
            assert suffix.removeprefix("/git/refs/heads/") == self.branch
            if self.cleanup_fault:
                return 403, None
            self.branch = None
            return 204, None
        if suffix == "/contents/.github/workflows" and method == "GET":
            assert query.get("ref") == [BASE_SHA]
            if self.workflow == "none":
                return 404, None
            if self.workflow == "unknown":
                return 200, [{"name": "anything.yml", "type": "file"}]
            return 200, [{"name": WORKFLOW_NAME, "type": "file"}]
        if suffix == "/contents/.github/workflows/" + WORKFLOW_NAME and method == "GET":
            wf = WORKFLOW_CONTENT if self.workflow == "safe" else "on: push\n"
            return 200, {"content": base64.b64encode(wf.encode()).decode()}
        if suffix.startswith("/contents/live-smoke-"):
            if method == "GET":
                if self.file is None:
                    return 404, None
                return 200, {"path": self.file, "content": self.content}
            if method == "PUT":
                assert body.get("branch") == self.branch
                assert self.branch not in ("main", "master")
                if self.put_fault == "before":
                    return 500, None
                self.file = suffix.removeprefix("/contents/")
                self.content = body["content"]
                self.head = NEW_SHA
                if self.put_fault == "after":
                    raise LabFailure("API connection interrupted; outcome may be uncertain")
                if self.put_fault == "tampered":
                    self.content = base64.b64encode(b"unknown content").decode()
                    raise LabFailure("API connection interrupted; outcome may be uncertain")
                return 201, {"commit": {"sha": NEW_SHA}}
        if suffix == "/commits/" + NEW_SHA and method == "GET":
            return 200, {"sha": NEW_SHA, "parents": [{"sha": BASE_SHA}],
                         "files": [{"filename": self.file, "status": "added"}]}
        if suffix == "/actions/workflows/" + WORKFLOW_NAME and method == "GET":
            return 200, {"id": 3, "path": ".github/workflows/" + WORKFLOW_NAME, "state": "active"}
        if suffix.endswith("/dispatches") and method == "POST":
            assert body["ref"] == self.branch
            if self.workflow_denied:
                return 403, None
            self.dispatched = True
            return (200, {"workflow_run_id": 45}) if self.modern_dispatch else (204, None)
        if suffix.endswith("/runs") and method == "GET":
            assert query["branch"] == [self.branch]
            assert query["head_sha"] == [NEW_SHA]
            assert self.dispatched
            return 200, {"workflow_runs": [{"id": 45, "head_branch": self.branch,
                       "head_sha": NEW_SHA, "workflow_id": 3, "event": "workflow_dispatch",
                       "status": "completed", "conclusion": "success"}]}
        raise AssertionError("fixture unexpected API call")


def run_lab(api, **flags):
    cfg = Config(enabled=True, repo=flags.pop("repo", LAB), **flags)
    return Lab(cfg, api, now=NOW, random_id=RAND, sleep=lambda _: None).run()


class GitHubLabTests(unittest.TestCase):
    def test_default_skip_never_reads_token(self):
        class Env(dict):
            def get(self, key, default=None):
                if "TOKEN" in key:
                    raise AssertionError("credential should not be read")
                return super().get(key, default)
        output = []
        self.assertEqual(main(Env(), output.append), 0)
        self.assertIn("SKIPPED", output[0])
        self.assertIn("no credential read", output[0])

    def test_isolated_token_absent_does_not_use_main_ci_token(self):
        output = []
        self.assertEqual(main({"RUN_LIVE_TESTS": "1", "GITHUB_TEST_REPO": LAB,
                               "GITHUB_TOKEN": "synthetic-main-token"}, output.append), 0)
        self.assertIn("SKIPPED", output[0])
        self.assertNotIn("synthetic-main-token", str(output))

    def test_primary_slug_blocked_before_network(self):
        api = Fixture()
        report = run_lab(api, repo=PRIMARY.swapcase(), write=True, delete=True)
        self.assertTrue(report.failed)
        self.assertEqual(api.calls, [])

    def test_distinct_slug_with_same_numeric_id_blocked(self):
        api = Fixture(same_id=True)
        report = run_lab(api, write=True)
        self.assertTrue(report.failed)
        self.assertFalse(any(method != "GET" for method, _, _ in api.calls))

    def test_no_repo_creation_without_both_flags(self):
        for flags in (dict(create=True, write=False), dict(create=False, write=True)):
            api = Fixture(preexisting=False)
            report = run_lab(api, repo=None, **flags)
            self.assertFalse(report.failed)
            self.assertEqual(api.calls, [])
            self.assertEqual(report.records[0][0], "SKIPPED")

    def test_existing_read_only_and_never_delete(self):
        api = Fixture()
        report = run_lab(api, write=False, delete=True)
        self.assertFalse(report.failed)
        self.assertTrue(all(m == "GET" for m, _, _ in api.calls))
        self.assertEqual(report.repo, LAB)
        self.assertTrue(any(s == "SKIPPED" and "no mutation" in m for s, m in report.records))

    def test_existing_public_not_eligible_for_write(self):
        api = Fixture(private=False)
        report = run_lab(api, write=True)
        self.assertTrue(report.failed)
        self.assertFalse(any(m != "GET" for m, _, _ in api.calls))

    def test_unknown_or_modified_workflow_refuses_branch_write(self):
        for workflow in ("unknown", "modified"):
            api = Fixture(workflow=workflow)
            report = run_lab(api, write=True)
            self.assertTrue(report.failed)
            self.assertFalse(any(m != "GET" for m, _, _ in api.calls))

    def test_existing_private_write_and_cleanup_not_repo_delete(self):
        api = Fixture()
        report = run_lab(api, write=True, delete=True, workflow=True)
        self.assertFalse(report.failed)
        self.assertIsNone(api.branch)
        self.assertIsNone(report.branch)
        self.assertFalse(api.repo_deleted)
        self.assertTrue(any(s == "PASSED" and "fixture readback" in m for s, m in report.records))
        self.assertTrue(any(s == "SKIPPED" and "workflow absent" in m for s, m in report.records))
        puts = [b for m, _, b in api.calls if m == "PUT"]
        self.assertEqual(len(puts), 1)
        self.assertNotIn(puts[0]["branch"], ("main", "master"))

    def test_existing_workflow_exact_fixture_dispatch_and_verify(self):
        api = Fixture(workflow="safe")
        report = run_lab(api, write=True, workflow=True)
        self.assertFalse(report.failed)
        self.assertTrue(api.dispatched)
        self.assertTrue(any(s == "PASSED" and "workflow run succeeded" in m for s, m in report.records))
        self.assertIsNone(api.branch)

    def test_workflow_modern_dispatch_response_still_checks_exact_run(self):
        api = Fixture(workflow="safe", modern_dispatch=True)
        report = run_lab(api, write=True, workflow=True)
        self.assertFalse(report.failed)
        self.assertTrue(api.dispatched)
        self.assertIsNone(api.branch)

    def test_workflow_access_denied_is_skipped_not_pass(self):
        api = Fixture(workflow="safe", workflow_denied=True)
        report = run_lab(api, write=True, workflow=True)
        self.assertFalse(report.failed)
        self.assertFalse(api.dispatched)
        self.assertTrue(any(s == "SKIPPED" and "dispatch unavailable" in m for s, m in report.records))

    def test_create_private_and_retain_without_delete(self):
        api = Fixture(preexisting=False)
        report = run_lab(api, repo=None, create=True, write=True)
        self.assertFalse(report.failed)
        self.assertTrue(api.exists)
        self.assertTrue(report.repo.startswith("testowner/colab-super-live-lab-"))
        self.assertIsNone(api.branch)
        self.assertFalse(api.repo_deleted)

    def test_create_private_delete_only_this_run(self):
        api = Fixture(preexisting=False)
        report = run_lab(api, repo=None, create=True, write=True, delete=True)
        self.assertFalse(report.failed)
        self.assertTrue(api.repo_deleted)
        self.assertIsNone(report.repo)
        self.assertIsNone(api.branch)

    def test_cleanup_after_definite_or_uncertain_commit_failure(self):
        for fault in ("before", "after"):
            api = Fixture(put_fault=fault)
            report = run_lab(api, write=True)
            self.assertTrue(report.failed)
            self.assertIsNone(api.branch)
            self.assertIsNone(report.branch)

    def test_unknown_branch_content_is_not_deleted(self):
        api = Fixture(put_fault="tampered")
        report = run_lab(api, write=True)
        self.assertTrue(report.failed)
        self.assertIsNotNone(report.branch)
        self.assertIsNotNone(api.branch)
        self.assertFalse(any(m == "DELETE" for m, _, _ in api.calls))

    def test_failed_branch_cleanup_never_deletes_repo(self):
        api = Fixture(preexisting=False, cleanup_fault=True)
        report = run_lab(api, repo=None, create=True, write=True, delete=True)
        self.assertTrue(report.failed)
        self.assertIsNotNone(report.branch)
        self.assertIsNotNone(report.repo)
        self.assertFalse(api.repo_deleted)

    def test_redaction_defense(self):
        synthetic = "fixture-secret"
        lines = ("Authorization: Bearer fixture-secret\nCookie: session=foo\n"
                 "Set-Cookie: bar=baz\nhttps://name:password@proxy.invalid:123\n"
                 "socks5://user:pass@proxy.invalid\nuser:pass@proxy.invalid\n"
                 "ghp_" + "x"*35 + "\n" + "github_pat_" + "z"*25)
        safe = redact(lines, (synthetic,))
        for item in (synthetic, "session=foo", "bar=baz", "password", "user:pass",
                     "ghp_", "github_pat_"):
            self.assertNotIn(item, safe)
        self.assertIn("[REDACTED]", safe)


if __name__ == "__main__":
    unittest.main(verbosity=2)

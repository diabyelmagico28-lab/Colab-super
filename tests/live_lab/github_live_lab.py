"""Explicitly gated, private GitHub smoke lab. Standard library only.

This is test infrastructure, not the production app's GitHub delivery engine.
Never imports production code or reads Git credentials, env files or CLI config.
"""
from __future__ import annotations

import base64
from dataclasses import dataclass, field
from datetime import datetime, timezone
import json
import os
import re
import secrets
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import (
    HTTPRedirectHandler, ProxyHandler, Request, build_opener,
)

PRIMARY = "diabyelmagico28-lab/Colab-super"
REPO_PATTERN = re.compile(r"(?P<owner>[A-Za-z0-9-]{1,39})/(?P<name>[A-Za-z0-9_.-]{1,100})\Z")
CREATED_PATTERN = re.compile(r"colab-super-live-lab-\d{8}T\d{6}Z-[0-9a-f]{16}\Z")
SHA_PATTERN = re.compile(r"[0-9a-f]{40}\Z")
WORKFLOW_NAME = "live-lab-smoke.yml"
WORKFLOW_CONTENT = (
    "name: Isolated live lab smoke\n"
    "on:\n"
    "  workflow_dispatch:\n"
    "permissions:\n"
    "  contents: read\n"
    "jobs:\n"
    "  smoke:\n"
    "    runs-on: ubuntu-latest\n"
    "    timeout-minutes: 2\n"
    "    steps:\n"
    "      - run: echo isolated-live-lab-ok\n"
)
MAX_RESPONSE = 1_048_576


def redact(value, provided=()):
    """Defense in depth. Never log raw response bodies or exceptions anyway."""
    text = str(value)
    for secret in provided:
        if secret:
            text = text.replace(secret, "[REDACTED]")
    text = re.sub(
        r"(?im)(\b(?:authorization|cookie|set-cookie|proxy-authorization)\s*[:=]\s*)[^\r\n]+",
        r"\1[REDACTED]", text)
    text = re.sub(
        r'(?i)("(?:authorization|cookie|set-cookie|proxy-authorization)"\s*:\s*")[^"]*(")',
        r"\1[REDACTED]\2", text)
    text = re.sub(r"(?i)\b((?:https?|socks[45]h?)://)[^/\s]+@(?=[^/\s]+)", r"\1[REDACTED]@", text)
    text = re.sub(r"(?<![\w/])[A-Za-z0-9_.%+-]+:[^\s/@]+@(?=[A-Za-z0-9.-]+(?::\d+)?\b)",
                  "[REDACTED]@", text)
    text = re.sub(r"\b(?:gh[pousr]_[A-Za-z0-9_]{8,}|github_pat_[A-Za-z0-9_]{8,})\b",
                  "[REDACTED]", text)
    text = re.sub(r"(?i)\bBearer\s+\S+", "Bearer [REDACTED]", text)
    return text


class LabFailure(Exception):
    """Messages are fixed diagnostic labels, never HTTP bodies or headers."""


class LabSkipped(Exception):
    pass


@dataclass(frozen=True)
class Config:
    enabled: bool = False
    repo: str | None = None
    create: bool = False
    write: bool = False
    delete: bool = False
    workflow: bool = False

    @classmethod
    def from_env(cls, env):
        return cls(
            env.get("RUN_LIVE_TESTS") == "1",
            env.get("GITHUB_TEST_REPO") or None,
            env.get("ALLOW_CREATE_TEST_REPO") == "1",
            env.get("ALLOW_LIVE_GITHUB_WRITE") == "1",
            env.get("DELETE_CREATED_LAB_REPO") == "1",
            env.get("ALLOW_LIVE_GITHUB_WORKFLOW") == "1",
        )


@dataclass
class Report:
    records: list[tuple[str, str]] = field(default_factory=list)
    repo: str | None = None
    branch: str | None = None

    def add(self, status, message):
        self.records.append((status, message))

    @property
    def failed(self):
        return any(status == "FAILED" for status, _ in self.records)


def validate_repo(value):
    if not isinstance(value, str) or len(value) > 140 or not REPO_PATTERN.fullmatch(value):
        raise LabFailure("invalid repository slug")
    if value.lower() == PRIMARY.lower():
        raise LabFailure("primary repository is prohibited")
    if value.rsplit("/", 1)[1] in (".", ".."):
        raise LabFailure("invalid repository name")
    return value


def validate_sha(value):
    if not isinstance(value, str) or not SHA_PATTERN.fullmatch(value):
        raise LabFailure("malformed commit identity")
    return value


def validate_branch(value):
    if (not isinstance(value, str) or len(value) > 200 or not value
            or value.startswith(("-", "/", "."))
            or not re.fullmatch(r"[A-Za-z0-9_./-]+", value)
            or ".." in value or "//" in value or value.endswith(("/", "."))
            or any(x in (".", "..") or x.endswith(".lock") for x in value.split("/"))):
        raise LabFailure("invalid default branch identity")
    return value


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class GitHubHTTP:
    """Fixed API origin, no proxy, redirects, shell, or unbounded body reads."""
    def __init__(self, token):
        if (not isinstance(token, str) or not token or len(token) > 1024
                or any(ord(c) < 33 or ord(c) > 126 for c in token)):
            raise LabFailure("invalid isolated credential format")
        self._token = token
        self._opener = build_opener(ProxyHandler({}), NoRedirect())

    def request(self, method, path, body=None):
        if (method not in ("GET", "POST", "PUT", "DELETE") or not isinstance(path, str)
                or not path.startswith("/") or path.startswith("//")
                or "\\" in path or ".." in path
                or any(ord(c) < 33 for c in path)):
            raise LabFailure("unsafe API request")
        payload = None if body is None else json.dumps(body, separators=(",", ":")).encode()
        if payload is not None and len(payload) > 32_768:
            raise LabFailure("request exceeds lab limit")
        req = Request("https://api.github.com" + path, data=payload, method=method,
                      headers={"Accept": "application/vnd.github+json",
                               "Authorization": "Bearer " + self._token,
                               "X-GitHub-Api-Version": "2022-11-28",
                               "Content-Type": "application/json",
                               "User-Agent": "colab-super-isolated-live-lab"})
        try:
            with self._opener.open(req, timeout=10) as response:
                if not 200 <= response.status < 300:
                    return response.status, None
                raw = response.read(MAX_RESPONSE + 1)
                if len(raw) > MAX_RESPONSE:
                    raise LabFailure("API response exceeds lab limit")
                try:
                    return response.status, json.loads(raw) if raw else None
                except (ValueError, UnicodeError):
                    raise LabFailure("malformed API response") from None
        except HTTPError as exc:
            # Never read or print an HTTP error response or its headers.
            try:
                return exc.code, None
            finally:
                exc.close()
        except (URLError, TimeoutError, OSError):
            raise LabFailure("API connection interrupted; outcome may be uncertain") from None


class Lab:
    def __init__(self, cfg, api, *, now=None, random_id=None, monotonic=time.monotonic,
                 sleep=time.sleep):
        self.cfg, self.api = cfg, api
        self.report = Report()
        self.created_repo = False
        self.branch_created = False
        self.possible_branch = False
        self.repo_id = None
        self.primary_id = None
        self.base = None
        self.branch = None
        self.default = None
        self.initial_sha = None
        self.final_sha = None
        self.workflow_ready = False
        self.run_id = None
        self.smoke_path = None
        self.smoke_content = b"Colab Super isolated GitHub smoke fixture\n"
        self.put_attempted = False
        self.monotonic, self.sleep = monotonic, sleep
        now = now or datetime.now(timezone.utc)
        self.stamp = now.strftime("%Y%m%dT%H%M%SZ") + "-" + (random_id or secrets.token_hex(8))
        if not re.fullmatch(r"\d{8}T\d{6}Z-[0-9a-f]{16}", self.stamp):
            raise LabFailure("invalid unique lab identity")

    def request(self, operation, method, path, expected, body=None):
        status, result = self.api.request(method, path, body)
        if status not in expected:
            raise LabFailure(f"{operation}: HTTP {status}")
        return status, result

    def get(self, operation, path, expected=(200,)):
        return self.request(operation, "GET", path, expected)

    def identity(self, data, expected):
        if not isinstance(data, dict):
            raise LabFailure("missing repository identity")
        canonical = validate_repo(data.get("full_name"))
        numeric_id = data.get("id")
        if (canonical.lower() != expected.lower()
                or type(numeric_id) is not int or numeric_id <= 0
                or numeric_id == self.primary_id):
            raise LabFailure("repository identity mismatch or primary repository")
        if self.repo_id is not None and self.repo_id != numeric_id:
            raise LabFailure("repository identity changed")
        return numeric_id

    def setup(self):
        # Must verify by immutable numeric ID too, not just case-insensitive slug.
        _, main = self.get("verify primary identity", "/repos/" + PRIMARY)
        if (not isinstance(main, dict) or type(main.get("id")) is not int
                or main["id"] <= 0 or not isinstance(main.get("full_name"), str)
                or main["full_name"].lower() != PRIMARY.lower()):
            raise LabFailure("primary identity not independently verified")
        self.primary_id = main["id"]
        if self.cfg.repo:
            candidate = validate_repo(self.cfg.repo)
            _, info = self.get("read lab repository", "/repos/" + candidate)
            self.repo_id = self.identity(info, candidate)
            self.report.repo = candidate
            self.report.add("PASSED", "existing lab identity verified distinct from primary")
        else:
            if not self.cfg.create or not self.cfg.write:
                raise LabSkipped("no GITHUB_TEST_REPO; creation requires both explicit create/write flags")
            _, user = self.get("read authenticated identity", "/user")
            login = user.get("login") if isinstance(user, dict) else None
            if not isinstance(login, str) or not re.fullmatch(r"[A-Za-z0-9-]{1,39}", login):
                raise LabFailure("invalid authenticated owner identity")
            name = "colab-super-live-lab-" + self.stamp
            candidate = validate_repo(login + "/" + name)
            status, _ = self.get("ensure new name absent", "/repos/" + candidate, (404,))
            self.report.repo = candidate
            # Record the candidate beforehand for manual inspection if the POST
            # outcome is uncertain; never auto-delete without confirmed ownership.
            _, info = self.request("create private lab", "POST", "/user/repos", (201,),
                                   {"name": name, "private": True, "auto_init": True,
                                    "description": "Isolated Colab Super live smoke lab"})
            self.repo_id = self.identity(info, candidate)
            if info.get("private") is not True:
                raise LabFailure("created lab is not private; no further writes")
            self.created_repo = True
            self.report.add("PASSED", "new private lab created: " + candidate)
        self.base = "/repos/" + self.report.repo
        if self.cfg.write and (info.get("private") is not True or info.get("archived") is True
                               or info.get("fork") is True):
            raise LabFailure("writes require an isolated private, non-archived, non-fork lab")
        self.default = validate_branch(info.get("default_branch"))
        _, ref = self.get("read default branch", self.base + "/git/ref/heads/" + quote(self.default, safe=""))
        if not isinstance(ref, dict) or ref.get("ref") != "refs/heads/" + self.default:
            raise LabFailure("default reference mismatch")
        obj = ref.get("object")
        if not isinstance(obj, dict):
            raise LabFailure("missing default commit")
        self.initial_sha = validate_sha(obj.get("sha"))
        self.report.add("PASSED", "authenticated read of lab default branch (no write)")

    def recheck_repo(self):
        _, data = self.get("recheck lab identity", self.base)
        self.identity(data, self.report.repo)
        if data.get("private") is not True or data.get("archived") is True or data.get("fork") is True:
            raise LabFailure("lab safety properties changed")

    def check_workflow_tree(self):
        # A branch write could trigger arbitrary pre-existing Actions. Only
        # an empty workflow directory or the exact manual smoke file is allowed.
        status, rows = self.get("inspect isolated workflow tree",
                                self.base + "/contents/.github/workflows?" +
                                urlencode({"ref": self.initial_sha}), (200, 404))
        if status == 404:
            return
        if (not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict)
                or rows[0].get("name") != WORKFLOW_NAME or rows[0].get("type") != "file"):
            raise LabFailure("unknown workflow files; refuse any branch write")
        _, file = self.get("read allowed workflow bytes",
                           self.base + "/contents/.github/workflows/" + WORKFLOW_NAME + "?" +
                           urlencode({"ref": self.initial_sha}))
        try:
            data = base64.b64decode(file["content"].replace("\n", ""), validate=True)
        except (KeyError, ValueError, TypeError, AttributeError):
            raise LabFailure("workflow bytes unavailable") from None
        if data != WORKFLOW_CONTENT.encode():
            raise LabFailure("workflow is not byte-identical to the safe manual fixture")
        self.workflow_ready = True

    def write_smoke(self):
        if not self.cfg.enabled or not self.cfg.write:
            raise LabFailure("test branch writes are not explicitly authorized")
        self.recheck_repo()
        self.check_workflow_tree()
        branch = "colab-super-live-lab-" + self.stamp
        if branch.lower() in ("main", "master", self.default.lower()):
            raise LabFailure("primary/default branch is prohibited")
        self.branch = branch
        ref_path = self.base + "/git/ref/heads/" + quote(branch, safe="")
        self.get("ensure test branch absent", ref_path, (404,))
        self.report.branch = branch
        # A timeout after creation is ambiguous. Reconcile via a guarded read in finally.
        self.possible_branch = True
        status, data = self.api.request("POST", self.base + "/git/refs",
                                        {"ref": "refs/heads/" + branch, "sha": self.initial_sha})
        if status != 201:
            # For a definite conflict/denial we never assume ownership.
            if 400 <= status < 500:
                self.possible_branch = False
                self.report.branch = None
            raise LabFailure(f"create isolated branch: HTTP {status}")
        self.branch_created = True
        if not isinstance(data, dict) or data.get("ref") != "refs/heads/" + branch:
            raise LabFailure("created branch identity mismatch")
        self.report.add("PASSED", "temporary branch created, distinct from default")
        smoke_path = self.smoke_path = "live-smoke-" + self.stamp + ".txt"
        content = self.smoke_content
        self.recheck_repo()
        # Verify absence before PUT; never overwrite an existing file.
        file_endpoint = self.base + "/contents/" + quote(smoke_path, safe="")
        self.get("ensure smoke file absent", file_endpoint + "?" + urlencode({"ref": branch}), (404,))
        self.put_attempted = True
        _, committed = self.request("commit fixture file", "PUT", file_endpoint, (201,),
                                    {"message": "Isolated smoke lab fixture",
                                     "content": base64.b64encode(content).decode(), "branch": branch})
        try:
            self.final_sha = validate_sha(committed["commit"]["sha"])
        except (KeyError, TypeError):
            raise LabFailure("missing smoke commit identity") from None
        if self.final_sha == self.initial_sha:
            raise LabFailure("smoke commit did not change the branch")
        _, ref = self.get("verify test branch commit", ref_path)
        _, file = self.get("read committed fixture", file_endpoint + "?" + urlencode({"ref": branch}))
        try:
            actual = base64.b64decode(file["content"].replace("\n", ""), validate=True)
            if (ref["ref"] != "refs/heads/" + branch or ref["object"]["sha"] != self.final_sha
                    or file.get("path") != smoke_path or actual != content):
                raise LabFailure("fixture commit/content mismatch")
        except (ValueError, KeyError, TypeError, AttributeError):
            raise LabFailure("malformed fixture readback") from None
        _, default = self.get("verify default branch untouched",
                              self.base + "/git/ref/heads/" + quote(self.default, safe=""))
        if default.get("object", {}).get("sha") != self.initial_sha:
            raise LabFailure("default branch moved externally; cannot verify unchanged")
        self.report.add("PASSED", "one test-branch commit and fixture readback; default unchanged")

    def dispatch(self):
        if not self.cfg.enabled or not self.cfg.write:
            raise LabFailure("workflow dispatch is not explicitly authorized")
        if not self.cfg.workflow:
            self.report.add("SKIPPED", "workflow requires ALLOW_LIVE_GITHUB_WORKFLOW=1")
            return
        if not self.workflow_ready:
            self.report.add("SKIPPED", "exact manual fixture workflow absent on default branch")
            return
        self.recheck_repo()
        wf = self.base + "/actions/workflows/" + WORKFLOW_NAME
        status, info = self.get("read smoke workflow", wf, (200, 403, 404))
        if status != 200:
            self.report.add("SKIPPED", "workflow absent or Actions read permission unavailable")
            return
        if (not isinstance(info, dict) or type(info.get("id")) is not int
                or info.get("path") != ".github/workflows/" + WORKFLOW_NAME
                or info.get("state") != "active"):
            self.report.add("SKIPPED", "workflow identity/status not eligible")
            return
        workflow_id = info["id"]
        status, result = self.api.request("POST", wf + "/dispatches", {"ref": self.branch})
        if status in (403, 404, 422):
            self.report.add("SKIPPED", f"GitHub workflow dispatch unavailable (HTTP {status})")
            return
        if status == 200:
            # Newer API versions return the run ID. Ignore returned URLs and
            # still verify branch, SHA and workflow identity using our fixed API.
            if not isinstance(result, dict) or type(result.get("workflow_run_id")) is not int:
                raise LabFailure("workflow dispatch response missing run identity")
            self.run_id = result["workflow_run_id"]
        elif status != 204:
            # A server error could mean dispatch occurred; do not retry.
            raise LabFailure(f"workflow dispatch outcome uncertain: HTTP {status}")
        deadline = self.monotonic() + 120
        query = urlencode({"branch": self.branch, "event": "workflow_dispatch",
                           "head_sha": self.final_sha, "per_page": 10})
        # Unique branch + exact SHA + workflow ID prevent unrelated run attribution.
        for _ in range(31):
            if self.monotonic() >= deadline:
                break
            _, result = self.get("poll isolated workflow", wf + "/runs?" + query)
            if not isinstance(result, dict) or not isinstance(result.get("workflow_runs"), list):
                raise LabFailure("malformed workflow run result")
            matches = [run for run in result["workflow_runs"] if isinstance(run, dict)
                       and run.get("head_branch") == self.branch
                       and run.get("head_sha") == self.final_sha
                       and run.get("workflow_id") == workflow_id
                       and run.get("event") == "workflow_dispatch"
                       and type(run.get("id")) is int]
            if len(matches) > 1:
                raise LabFailure("multiple matching workflow runs; ambiguous")
            if matches:
                run = matches[0]
                if self.run_id is not None and run["id"] != self.run_id:
                    raise LabFailure("workflow run identity changed")
                self.run_id = run["id"]
                if run.get("status") == "completed":
                    if run.get("conclusion") != "success":
                        raise LabFailure("isolated workflow did not succeed")
                    self.report.add("PASSED", "verified exact isolated workflow run succeeded")
                    return
            self.sleep(4)
        raise LabFailure("workflow outcome not verified within 120 seconds")

    def verify_uncertain_commit(self, head):
        """Reconcile one uncertain PUT without risking other branch content."""
        if not self.branch_created or not self.put_attempted or self.final_sha is not None:
            raise LabFailure("branch changed unexpectedly")
        validate_sha(head)
        _, commit = self.get("reconcile uncertain fixture commit", self.base + "/commits/" + head)
        if not isinstance(commit, dict) or commit.get("sha") != head:
            raise LabFailure("uncertain commit identity mismatch")
        parents, files = commit.get("parents"), commit.get("files")
        if (not isinstance(parents, list) or len(parents) != 1
                or not isinstance(parents[0], dict) or parents[0].get("sha") != self.initial_sha
                or not isinstance(files, list) or len(files) != 1
                or not isinstance(files[0], dict)
                or files[0].get("filename") != self.smoke_path
                or files[0].get("status") != "added"):
            raise LabFailure("unknown change on test branch")
        _, file = self.get("reconcile fixture bytes",
                           self.base + "/contents/" + quote(self.smoke_path, safe="") + "?" +
                           urlencode({"ref": head}))
        try:
            actual = base64.b64decode(file["content"].replace("\n", ""), validate=True)
        except (KeyError, TypeError, ValueError, AttributeError):
            raise LabFailure("uncertain fixture readback malformed") from None
        if file.get("path") != self.smoke_path or actual != self.smoke_content:
            raise LabFailure("uncertain fixture content mismatch")

    def cleanup(self):
        if self.possible_branch:
            try:
                self.recheck_repo()
                if (self.branch != "colab-super-live-lab-" + self.stamp
                        or self.branch.lower() in ("main", "master", self.default.lower())):
                    raise LabFailure("branch cleanup identity unsafe")
                ref_path = self.base + "/git/ref/heads/" + quote(self.branch, safe="")
                status, data = self.get("read branch before cleanup", ref_path, (200, 404))
                if status == 200:
                    expected_sha = self.final_sha or self.initial_sha
                    if data.get("ref") != "refs/heads/" + self.branch:
                        raise LabFailure("branch cleanup reference mismatch")
                    # If create/PUT result was uncertain or the branch changed,
                    # never delete an unverified branch (even when name matches).
                    actual_sha = data.get("object", {}).get("sha")
                    if actual_sha != expected_sha:
                        self.verify_uncertain_commit(actual_sha)
                    # A unique, previously absent branch at the exact expected
                    # commit is safe to reconcile after an interrupted create.
                    self.request("delete isolated branch", "DELETE",
                                 self.base + "/git/refs/heads/" + quote(self.branch, safe=""), (204,))
                    self.get("verify isolated branch removed", ref_path, (404,))
                self.report.branch = None
                self.report.add("PASSED", "temporary branch cleanup verified")
            except Exception:
                self.report.add("FAILED", "branch cleanup not verified; review reported branch manually")
        if self.created_repo:
            if self.cfg.delete and self.cfg.write and self.report.branch is None:
                try:
                    self.recheck_repo()
                    if (not CREATED_PATTERN.fullmatch(self.report.repo.rsplit("/", 1)[1])
                            or self.report.repo.rsplit("/", 1)[1] != "colab-super-live-lab-" + self.stamp):
                        raise LabFailure("repository cleanup name is unsafe")
                    self.request("delete this-run private lab", "DELETE", self.base, (204,))
                    self.get("verify isolated repo removed", self.base, (404,))
                    self.report.add("PASSED", "this-run private lab repository deletion verified: " + self.report.repo)
                    self.report.repo = None
                except Exception:
                    self.report.add("FAILED", "repository deletion not verified; review reported lab manually")
            else:
                self.report.add("SKIPPED", "lab repository retained (deletion not authorized or branch cleanup unverified)")
        elif self.report.repo is not None:
            self.report.add("SKIPPED", "pre-existing or unconfirmed repository is never deleted")

    def run(self):
        if not self.cfg.enabled:
            self.report.add("SKIPPED", "RUN_LIVE_TESTS=1 not set")
            return self.report
        try:
            # Validate explicit target before any request, even the primary read.
            if self.cfg.repo:
                validate_repo(self.cfg.repo)
            elif not self.cfg.create or not self.cfg.write:
                raise LabSkipped("no GITHUB_TEST_REPO; creation requires both explicit create/write flags")
            self.setup()
            if self.cfg.write:
                self.write_smoke()
                self.dispatch()
            else:
                self.report.add("SKIPPED", "ALLOW_LIVE_GITHUB_WRITE=1 not set; no mutation or dispatch")
        except LabSkipped as exc:
            self.report.add("SKIPPED", str(exc))
        except LabFailure as exc:
            self.report.add("FAILED", str(exc))
        except Exception:
            # Never log unexpected exception repr/traceback/HTTP bodies.
            self.report.add("FAILED", "unexpected lab error (details suppressed to protect credentials)")
        finally:
            if self.base or self.created_repo:
                self.cleanup()
        return self.report


def main(env=None, emit=print):
    env = os.environ if env is None else env
    cfg = Config.from_env(env)
    if not cfg.enabled:
        emit("SKIPPED: RUN_LIVE_TESTS=1 not set; no credential read or network request")
        return 0
    if not cfg.repo and not (cfg.create and cfg.write):
        emit("SKIPPED: no isolated repository; creation flags not fully enabled")
        return 0
    # No fallback to GITHUB_TOKEN (often the main repository's CI token).
    token = env.get("GITHUB_TEST_TOKEN")
    if not token:
        emit("SKIPPED: isolated GITHUB_TEST_TOKEN absent")
        return 0
    try:
        report = Lab(cfg, GitHubHTTP(token)).run()
    except LabFailure as exc:
        emit(redact("FAILED: " + str(exc), (token,)))
        return 1
    for status, message in report.records:
        emit(redact(f"{status}: {message}", (token,)))
    if report.repo:
        # Repo slugs are validated; never reflect arbitrary API body strings.
        emit(redact("LAB RETAINED/REVIEW (not proof of ownership): " + report.repo + " https://github.com/" + report.repo, (token,)))
    if report.branch:
        emit(redact("BRANCH RETAINED/REVIEW (verify ownership before manual deletion): " + report.branch, (token,)))
    return int(report.failed)


if __name__ == "__main__":
    raise SystemExit(main())

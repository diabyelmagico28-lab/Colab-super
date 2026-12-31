"""Super 7.1: inspect one administrator-pinned Git snapshot. No execution tools."""
import asyncio
import hashlib
import json
import os
import re
import shutil
from pathlib import Path

from aiohttp import web

SOURCE = {".dart", ".py", ".swift", ".kt", ".java", ".ts", ".tsx", ".js",
          ".jsx", ".go", ".rs", ".cpp", ".h", ".m", ".mm", ".md"}
BLOCKED = {"build", "vendor", "node_modules", "pods", "dist", "secrets", "credentials"}
LIMIT = 2 * 1024 * 1024


async def _git(root, *args):
    # Fixed commands only. No client-supplied revision, path, environment or shell.
    binary = shutil.which("git")
    if not binary:
        raise web.HTTPServiceUnavailable()
    proc = await asyncio.create_subprocess_exec(
        binary, "--no-pager", "--no-replace-objects", "--git-dir", str(root / ".git"),
        *args, cwd=root, stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL,
        env={"PATH": os.defpath, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
             "GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "", "GIT_OPTIONAL_LOCKS": "0"})
    try:
        data = bytearray()
        while block := await proc.stdout.read(65536):
            if len(data) + len(block) > LIMIT:
                raise web.HTTPRequestEntityTooLarge(max_size=LIMIT, actual_size=len(data)+len(block))
            data.extend(block)
        if await proc.wait():
            raise web.HTTPConflict()
        return bytes(data)
    finally:
        if proc.returncode is None:
            try:
                proc.kill()
            except ProcessLookupError:
                pass
            await proc.communicate()


def _files(raw):
    for entry in raw.split(b"\0"):
        if not entry:
            continue
        meta, _, path = entry.partition(b"\t")
        if not meta.startswith((b"100644 blob ", b"100755 blob ")):
            continue
        name = path.decode("utf-8", errors="replace")
        parts = name.lower().split("/")
        if len(name) > 240 or not re.fullmatch(r"[\w./ +@-]+", name):
            continue
        if any(not p or p.startswith(".") or p in BLOCKED for p in parts):
            continue
        if re.search(r"(^|[._/-])(secret[s]?|credentials?|tokens?|private[_-]?key)([._/-]|$)", name, re.I):
            continue
        if Path(name).suffix.lower() in SOURCE:
            yield name


def _test(path):
    p = Path(path)
    return bool({"tests", "test", "checks"}.intersection(p.parts)
                or p.name.startswith("test_") or p.stem.endswith(("_test", "Test", ".test")))


class ProjectReview:
    def __init__(self):
        self.project, self.root, self.branch, self.commit = (
            os.getenv("COLAB_REVIEW_" + key, "") for key in ("PROJECT", "ROOT", "BRANCH", "COMMIT")
        )
        self.busy = asyncio.Lock()

    async def inspect(self, data, epoch):
        if data.get("epoch") != epoch:
            raise web.HTTPConflict()
        if set(data) != {"epoch", "project", "mode", "action", "query"} or (
                data["mode"] != "review" or data["action"] != "index"):
            raise web.HTTPForbidden()
        if not self.project or not self.root or not self.branch or not self.commit:
            raise web.HTTPServiceUnavailable()
        if data["project"] != self.project:
            raise web.HTTPForbidden()
        query = data["query"]
        if not isinstance(query, str) or not re.fullmatch(r"[\w. +@-]{0,80}", query):
            raise web.HTTPBadRequest()
        query = query.strip().casefold()
        if (not re.fullmatch("[a-f0-9]{40}", self.commit)
                or not re.fullmatch(r"[\w./-]{1,120}", self.branch)
                or ".." in self.branch):
            raise web.HTTPServiceUnavailable()
        root = Path(self.root)
        if (not root.is_absolute() or not root.is_dir() or root.resolve() != root
                or not (root/".git").is_dir() or (root/".git").is_symlink()):
            raise web.HTTPServiceUnavailable()
        if self.busy.locked():
            raise web.HTTPTooManyRequests()
        async with self.busy:
            try:
                return await asyncio.wait_for(self._index(root, query), 8)
            except TimeoutError:
                raise web.HTTPGatewayTimeout()
            except OSError:
                raise web.HTTPServiceUnavailable()

    async def _index(self, root, query):
        ref = "refs/heads/" + self.branch
        actual = await _git(root, "rev-parse", "--verify", ref+"^{commit}")
        if actual.strip() != self.commit.encode():
            raise web.HTTPConflict()
        raw = await _git(root, "ls-tree", "-r", "-z", self.commit)
        files = sorted(_files(raw))
        matches = [p for p in files if query in p.casefold()]
        sources = [p for p in matches if not _test(p)]
        tests = [p for p in matches if _test(p)]
        report = dict(project=self.project, branch=self.branch, commit=self.commit,
                      mode="review", total=len(files), matches=len(matches),
                      sources=sources[:20], tests=tests[:12], testCount=len(tests))
        # A stable, scoped receipt for a pure read; retries do not create a second task.
        material = json.dumps([query, report], sort_keys=True).encode()
        report["receipt"] = hashlib.sha256(material).hexdigest()
        return report

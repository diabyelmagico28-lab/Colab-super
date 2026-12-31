"""Read a selected failed job. Never forward authorization to the log host."""

import re
import asyncio
from urllib.parse import urlsplit
from aiohttp import web, ClientError
from .agent_tasks import valid_path


async def fetch(client, repo, job, branch, commit, token, *, run=None):
    if not re.fullmatch(r"[A-Za-z0-9_-]+/[A-Za-z0-9_][A-Za-z0-9_.-]*", repo) or not token:
        raise web.HTTPServiceUnavailable()
    if not isinstance(job, str) or not re.fullmatch(r"[1-9][0-9]{0,17}", job):
        raise web.HTTPBadRequest()
    url = f"https://api.github.com/repos/{repo}/actions/jobs/{job}"
    headers = {"Authorization": "Bearer " + token, "Accept": "application/vnd.github+json"}
    try:
        async with asyncio.timeout(15):
            async with client.get(url, headers=headers, allow_redirects=False) as r:
                if r.status != 200:
                    raise web.HTTPBadGateway()
                data = await r.json()
                if (
                    str(data.get("id")) != job
                    or (run is not None and data.get("run_id") != run)
                    or data.get("head_sha") != commit
                    or data.get("head_branch") != branch
                    or data.get("conclusion") != "failure"
                ):
                    raise web.HTTPConflict()
            async with client.get(url + "/logs", headers=headers, allow_redirects=False) as r:
                link = r.headers.get("Location", "")
                u = urlsplit(link)
                if (
                    r.status != 302
                    or u.scheme != "https"
                    or u.username is not None
                    or u.port not in (None, 443)
                    or not (u.hostname or "").endswith(
                        (".blob.core.windows.net", ".actions.githubusercontent.com")
                    )
                ):
                    raise web.HTTPBadGateway()
            async with client.get(link, allow_redirects=False) as r:
                if r.status != 200:
                    raise web.HTTPBadGateway()
                buf = bytearray()
                async for part in r.content.iter_chunked(65536):
                    buf.extend(part)
                    if len(buf) > 2_000_000:
                        raise web.HTTPRequestEntityTooLarge(max_size=2_000_000, actual_size=len(buf))
                return buf.decode(errors="replace")
    except (TimeoutError, ClientError, ValueError, AttributeError):
        raise web.HTTPBadGateway()


def diagnoses(log):
    items = []
    for line in log.splitlines():
        line = line[:2048]
        match = re.search(
            r"(?:^|\s)([\w./-]+\.(?:dart|swift|kt|py)):(\d{1,7})(?::\d+)?:?\s*(?:error|fatal)", line, re.I
        )
        if not match:
            match = re.search(r'File "([\w./-]+\.py)", line (\d{1,7})', line)
        if not match:
            match = re.search(r"::error file=([\w./-]+),line=(\d{1,7})(?:,|::)", line, re.I)
        if not match:
            match = re.search(r"ERROR[|][A-Z_]+[|][A-Z_]+[|]([\w./-]+[.]dart)[|](\d{1,7})[|]", line)
        if (
            match
            and valid_path(match[1])
            and int(match[2]) > 0
            and not re.search(r"gh[pousr]_|github_pat_|[A-Za-z0-9_-]{32,}", match[1], re.I)
        ):
            item = dict(path=match[1], line=int(match[2]))
            if item not in items:
                items.append(item)
        if len(items) >= 12:
            break
    return items


def fix_python(text, line):
    """At most two distinct changes. Never import or execute a project file."""
    attempted = set()
    while True:
        try:
            compile(text, "<repair>", "exec", dont_inherit=True)
            if attempted:
                return text
            break
        except (ValueError, RecursionError):
            break
        except SyntaxError as exc:
            if (
                len(attempted) >= 2
                or not exc.lineno
                or exc.lineno in attempted
                or (not attempted and exc.lineno != line)
                or exc.msg != "expected ':'"
            ):
                break
            lines = text.splitlines(keepends=True)
            index = exc.lineno - 1
            if index >= len(lines) or "#" in lines[index]:
                break
            value = lines[index].rstrip()
            lines[index] = value + ":" + lines[index][len(value) :]
            attempted.add(exc.lineno)
            text = "".join(lines)
    raise web.HTTPUnprocessableEntity()

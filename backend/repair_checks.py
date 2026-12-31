"""Bounded syntax repair in isolation. No application code or build commands run."""

import asyncio
import os
from pathlib import Path
import re
import tempfile
from aiohttp import web


async def dart_check(text):
    binary = Path(os.getenv("COLAB_AGENT_DART", ""))
    if not binary.is_absolute() or not binary.is_file() or not os.access(binary, os.X_OK):
        raise web.HTTPServiceUnavailable()
    with tempfile.TemporaryDirectory() as root:
        try:
            p = await asyncio.create_subprocess_exec(
                str(binary),
                "format",
                "--output=none",
                stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.PIPE,
                cwd=root,
                env={"HOME": root, "DART_SUPPRESS_ANALYTICS": "true", "CI": "true", "LANG": "C.UTF-8"},
            )
        except OSError:
            raise web.HTTPServiceUnavailable()
        try:
            _, err = await asyncio.wait_for(p.communicate(text.encode()), 5)
        finally:
            if p.returncode is None:
                try:
                    p.kill()
                except ProcessLookupError:
                    pass
                await p.communicate()
    if p.returncode == 0:
        return None
    if p.returncode != 65:
        raise web.HTTPServiceUnavailable()
    match = re.search(rb"line (\d+), column (\d+) of [^\n]*?: Expected to find ';'\.", err)
    if not match:
        raise web.HTTPUnprocessableEntity()
    return int(match[1]), int(match[2])


async def fix_dart(text, line):
    changed = set()
    while True:
        fault = await dart_check(text)
        if not fault:
            if changed:
                return text
            break
        n, col = fault
        rows = text.splitlines(keepends=True)
        if len(changed) >= 2 or n in changed or (not changed and n != line) or not 1 <= n <= len(rows):
            break
        code = rows[n - 1].rstrip()
        if (
            not code
            or col not in (len(code.encode("utf-16-le")) // 2, len(code.encode("utf-16-le")) // 2 + 1)
            or "//" in code
            or code.endswith((";", "{", "}", ":"))
        ):
            break
        changed.add(n)
        rows[n - 1] = code + ";" + rows[n - 1][len(code) :]
        text = "".join(rows)
    raise web.HTTPUnprocessableEntity()

"""Line-addressed references and explicit, immutable export of an approved file."""

import os
from pathlib import Path
import re
import tempfile
from aiohttp import web


def references(source):
    return [
        i
        for i, line in enumerate((source or "").splitlines(), 1)
        if re.match(
            r"^\s*(?:async\s+)?(?:def|class|func|fun|void|enum|struct|interface|function)\s+\w+", line
        )
    ][:32]


def export_file(review, t):
    root = Path(os.getenv("COLAB_AGENT_EXPORT_ROOT", ""))
    if (
        not root.is_absolute()
        or root.resolve() != root
        or not root.is_dir()
        or root.is_relative_to(Path(review.root))
    ):
        raise web.HTTPServiceUnavailable()
    folder = root / t["receipt"]
    if not folder.exists():
        with tempfile.TemporaryDirectory(dir=root) as tmp:
            work = Path(tmp) / "output"
            file = work / t["path"]
            file.parent.mkdir(mode=0o700, parents=True)
            file.write_bytes(t["after"].encode())
            work.rename(folder)
    file = folder / t["path"]
    if file.resolve() != file or not file.is_file() or file.read_bytes() != t["after"].encode():
        raise web.HTTPConflict()
    return t["receipt"] + "/" + t["path"]

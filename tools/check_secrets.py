"""Lightweight local preflight. Never echo matched values or transmit file contents."""

from pathlib import Path
import re
import subprocess

rules = [
    re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"),
    re.compile(rb"(?:gh[pousr]_|github_pat_|sk-(?:or-v1-|proj-)?|AIza)[A-Za-z0-9_-]{32,}"),
    re.compile(rb"""(?:COLAB_TOKEN|GEMINI_API_KEY|OPENROUTER_API_KEY)\s*=\s*["'][\w-]{32,}["']"""),
]
bad = set()
names = subprocess.check_output(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"])
for name in names.split(b"\0"):
    if not name:
        continue
    path = Path(name.decode())
    if path.is_symlink() or not path.is_file():
        continue
    data = path.read_bytes()
    if any(rule.search(data) for rule in rules):
        bad.add(str(path))
if bad:
    raise SystemExit("Review potential credentials in " + ", ".join(sorted(bad)))

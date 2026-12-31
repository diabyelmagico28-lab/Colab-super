"""Defensive redaction for diagnostic text; never log raw headers or bodies."""
import re

_HEADER = re.compile(r"(?im)\b(authorization|cookie|set-cookie|x-goog-api-key|api[-_ ]?key)\s*[:=]\s*[^\r\n]+")
_PROXY = re.compile(r"(?i)(https?|socks5h?|socks4)://[^\s/@]+:[^\s/@]+@")
_BEARER = re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{8,}")
_TOKEN = re.compile(r"\b(?:github_pat_|gh[pousr]_|sk-|AIza)[A-Za-z0-9_-]{10,}")


def redact(value):
    text = _HEADER.sub(lambda m: m.group(1) + ": [REDACTED]", str(value))
    text = _PROXY.sub(lambda m: m.group(1) + "://[REDACTED]@", text)
    return _TOKEN.sub("[REDACTED]", _BEARER.sub("Bearer [REDACTED]", text))

"""Defensive redaction for diagnostic text; never log raw headers or bodies."""
import re
from urllib.parse import unquote, unquote_plus

# Match raw headers and Python/JSON mapping keys. Quoted values can contain
# escaped quotes and newlines. For malformed or composite values, discard
# the remainder of the diagnostic rather than guessing where a secret ends.
_HEADER = re.compile(
    r"""(?im)(?<![\w-])(?P<prefix>(?P<quoted>["'])?(?:proxy-authorization|authorization|"""
    r"""set-cookie2?|cookie2?|x-goog-api-key|api[-_ ]?key)(?(quoted)(?P=quoted))[ \t]*[:=][ \t]*)"""
    r"""(?P<value>(?(quoted)"""
    r"""(?:\[REDACTED\]|"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*'|[\s\S]*)"""
    r"""|(?:\r?\n[ \t]*)?[^\r\n]*(?:\r?\n[ \t]+[^\r\n]*)*))"""
)
# Also recognize userinfo without a scheme (e.g. --proxy-server=user:pass@host).
# The host lookahead allows bracketed IPv6; only the credentials are replaced.
_PROXY = re.compile(
    r"""(?i)(?<![\w%])(?P<scheme>(?:https?|socks5h?|socks4a?)://)?"""
    r"""[^\s/:'"<>@\\=]+:[^\s/@'"<>\\]+@"""
    r"""(?=\[[0-9a-f:.%]+\]|[a-z0-9][a-z0-9._-]*)"""
)
_BEARER = re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{8,}")
_TOKEN = re.compile(r"\b(?:github_pat_|gh[pousr]_|sk-|AIza)[A-Za-z0-9_-]{10,}")
_PERCENT = re.compile(r"%[0-9a-fA-F]{2}")
# Decoded URI userinfo can contain spaces or reserved characters that would
# make the normal raw proxy regex stop early. On encoded diagnostics only,
# conservatively reject a colon/userinfo-at-host shape on the same line.
_DECODED_PROXY = re.compile(
    r"(?i)(?:https?|socks5h?|socks4a?)://[^\r\n]+:[^\r\n]+@"
    r"""|[^\s:'"<>@]+:[^\r\n]+@(?=\[[0-9a-f:.%]+\]|[a-z0-9])"""
)



def _raw_redaction(text):
    def header(match):
        value = match.group("value")
        marker = "[REDACTED]"
        if match.group("quoted") and value.startswith(('"', "'")) and value.endswith(value[0]) and len(value) > 1:
            marker = value[0] + marker + value[0]
        return match.group("prefix") + marker

    text = _HEADER.sub(header, text)
    text = _PROXY.sub(lambda m: (m.group("scheme") or "") + "[REDACTED]@", text)
    return _TOKEN.sub("[REDACTED]", _BEARER.sub("Bearer [REDACTED]", text))


def redact(value):
    text = _raw_redaction(str(value))
    # Inspect encoded copies, without returning decoded credentials. If URL
    # decoding reveals a sensitive format, discard the diagnostic as a whole:
    # decoding can turn escaped delimiters in a password into literal ones,
    # so a partial substitution on the decoded copy would not be safe.
    # Inspect both URI percent encoding and HTML form encoding. A literal
    # '+' is preserved in ordinary diagnostic output; only the detection copy
    # treats it as a space. Repeat each decoder at most four layers, never
    # return decoded text, and fail closed if an encoded layer remains.
    for decoder in (unquote, unquote_plus):
        decoded = text
        for _ in range(4):
            if not (_PERCENT.search(decoded) or (decoder is unquote_plus and "+" in decoded)):
                break
            candidate = decoder(decoded)
            if candidate == decoded:
                break
            if _raw_redaction(candidate) != candidate or _DECODED_PROXY.search(candidate):
                return "[REDACTED]"
            decoded = candidate
        else:
            if _PERCENT.search(decoded) or (decoder is unquote_plus and "+" in decoded):
                return "[REDACTED]"
    return text

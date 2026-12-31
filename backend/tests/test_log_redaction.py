"""Regression coverage for synthetic credentials in diagnostic text."""
import json
import unittest
from urllib.parse import quote

from backend.log_redaction import redact


class DiagnosticRedaction(unittest.TestCase):
    def assert_hidden(self, source, *markers):
        output = redact(source)
        for marker in markers:
            with self.subTest(format=source.split(":", 1)[0], marker=marker):
                self.assertNotIn(marker, output)
        self.assertIn("[REDACTED]", output)

    def test_headers_case_insensitive(self):
        for name in ("Cookie", "sEt-CoOkIe", "COOKIE2", "Proxy-Authorization",
                     "pRoXy-AuThOrIzAtIoN", "Set-Cookie2", "Authorization",
                     "X-Goog-Api-Key", "api_key"):
            with self.subTest(header=name):
                self.assert_hidden(f"{name}: fixture-hidden-value", "fixture-hidden-value")
                self.assert_hidden(f"{name}=fixture-hidden-value", "fixture-hidden-value")

    def test_folded_and_multiline(self):
        self.assert_hidden(
            "Cookie: fixture-first\r\n\tfixture-folded\r\n  fixture-second\nPublic: safe",
            "fixture-first", "fixture-folded", "fixture-second")
        self.assert_hidden("Proxy-Authorization:\n  fixture-nextline", "fixture-nextline")
        self.assert_hidden('Cookie: "fixture-quoted"; extra=fixture-tail',
                           "fixture-quoted", "fixture-tail")
        self.assert_hidden('"Cookie": "fixture-line\nfixture-continuation"',
                           "fixture-line", "fixture-continuation")

    def test_dict_json_and_escaped_quotes(self):
        source = {"Cookie": 'fixture-one="escaped"; other=fixture-two',
                  "SET-COOKIE": "fixture-three", "Cookie2": "fixture-four",
                  "Proxy-Authorization": "Basic fixture-five"}
        for encoded in (str(source), json.dumps(source)):
            self.assert_hidden(encoded, *("fixture-" + x for x in ("one","two","three","four","five")))
        self.assert_hidden(str({"Cookie": ["fixture-array-one", "fixture-array-two"]}),
                           "fixture-array-one", "fixture-array-two")
        self.assert_hidden('"Cookie": "fixture-unterminated\nfixture-tail',
                           "fixture-unterminated", "fixture-tail")

    def test_encoded_credentials(self):
        for raw in ("Cookie: sid=fixture-encoded-cookie",
                    "Set-Cookie=fixture-encoded-setcookie",
                    "Cookie2: fixture-encoded-cookie2",
                    "Proxy-Authorization: Basic fixture-encoded-auth",
                    "socks5h://fixture-encoded-user:fixture-encoded-pass@[2001:db8::1]:9000"):
            for value in (quote(raw, safe=""), quote(quote(raw, safe=""), safe="")):
                self.assert_hidden(value, "fixture-encoded")
        self.assert_hidden("Cookie: sid=fixture%20encoded%40cookie", "fixture%20encoded")
        self.assert_hidden(quote("socks5h://fixture-user:fixture pass/word@[2001:db8::1]:8080", safe=""),
                           "fixture-user", "fixture%20pass")
        self.assert_hidden("--proxy-server=https://fixture%40user:fixture%3Apass%40word@[2001:db8::1]:8080",
                           "fixture%40user", "fixture%3Apass")

    def test_proxy_schemes_ipv6_and_schemeless(self):
        for scheme in ("http", "https", "socks5", "socks5h", "socks4", ""):
            for host in ("proxy.invalid:8080", "[2001:db8::5]:9000"):
                prefix = scheme + "://" if scheme else ""
                with self.subTest(scheme=scheme, host=host):
                    self.assert_hidden(f"--proxy-server={prefix}fixture-user:fixture-pass@{host}",
                                       "fixture-user", "fixture-pass")
        self.assert_hidden("proxy=fixture-user:fixture-pass@[::1]:1080", "fixture-user", "fixture-pass")
        self.assert_hidden("proxy=https://fixture-user:fixture;pass@proxy.invalid:8080",
                           "fixture-user", "fixture;pass")

    def test_non_sensitive_diagnostics_still_readable(self):
        for value in ("Public status: success", "cookie_policy: documented",
                      "https://proxy.invalid:8080", "https://example.invalid/a%20b",
                      "mail user@example.invalid", "time: 12:30"):
            self.assertEqual(redact(value), value)
        self.assertIn("Public: safe", redact("Cookie: fixture-hidden\nPublic: safe"))
        self.assertIn("other", redact('{"Cookie":"fixture-hidden","other":"safe"}'))
        result = redact("Cookie: fixture-hidden")
        self.assertEqual(redact(result), result)

"""Synthetic form-encoding regression, independent of any real secret."""
import unittest
from urllib.parse import quote, quote_plus, unquote_plus

from backend.log_redaction import redact


class FormRedaction(unittest.TestCase):
    def test_varied_headers_encoded_as_form_once_or_repeated(self):
        marker = "fixture-confidential-marker"
        for header in ("Cookie", "cOoKiE2", "SET-COOKIE", "pRoXy-AuThOrIzAtIoN"):
            raw = header + " : " + marker
            for encode in (quote_plus, lambda s: quote_plus(quote_plus(s)),
                           lambda s: quote(quote_plus(s), safe="")):
                source = encode(raw)
                self.assertNotIn(marker, redact(source))
                self.assertNotIn(marker, unquote_plus(redact(source)))

    def test_form_and_percent_encoding_of_value(self):
        marker = "fixture secret @ value"
        source = quote_plus("Proxy-Authorization = Basic " + marker)
        result = redact(source)
        self.assertNotIn(quote_plus(marker), result)
        self.assertNotIn(marker, unquote_plus(result))
        self.assertIn("[REDACTED]", result)

    def test_bounded_layers_fail_closed_and_safe_plus_is_preserved(self):
        source = "Cookie : fixture-marker"
        for _ in range(7):
            source = quote_plus(source)
        self.assertEqual(redact(source), "[REDACTED]")
        for safe in ("2+2=4", "public search: x+y", "https://public.invalid/a%20b"):
            self.assertEqual(redact(safe), safe)

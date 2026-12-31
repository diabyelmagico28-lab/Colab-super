import io
import unittest
from contextlib import redirect_stdout
from urllib.parse import parse_qs, urlsplit
from tools.github_app_check import main, REGISTER


class Config(unittest.TestCase):
    def test_private_read_only_link(self):
        link = urlsplit(REGISTER)
        self.assertEqual(link.netloc, "github.com")
        query = parse_qs(link.query)
        for key, value in (("public", "false"), ("webhook_active", "false"),
                           ("contents", "read"), ("actions", "read")):
            self.assertEqual(query[key], [value])

    def test_reports_only_names(self):
        for secret, expected in [("private-fixture", 0), ("private-fixture\n", 2)]:
            stream = io.StringIO()
            with redirect_stdout(stream):
                result = main(dict(COLAB_GITHUB_CLIENT_ID="fixture-id", COLAB_GITHUB_CLIENT_SECRET=secret,
                                   COLAB_REVIEW_PROJECT="private-project", COLAB_AGENT_ACCESS="write"))
            self.assertEqual(result, expected)
            for value in ("private-fixture", "fixture-id", "private-project"):
                self.assertNotIn(value, stream.getvalue())

    def test_missing_environment(self):
        with redirect_stdout(io.StringIO()):
            self.assertEqual(main({}), 2)

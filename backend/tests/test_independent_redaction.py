import json,unittest
from backend.log_redaction import redact
class Redaction(unittest.TestCase):
    def test_header_json_and_proxy_credentials_are_redacted(self):
        # Synthetic markers only. Structured browser/model text is a permitted
        # input to the production redactor, not just HTTP header lines.
        samples=[
            (json.dumps({"Cookie":"sid=fixture-private-cookie","Set-Cookie":"sid=fixture-private-setcookie"}), ["fixture-private-cookie","fixture-private-setcookie"]),
            ("proxy=fixture-user:fixture-private-pass@proxy.invalid:8080",["fixture-private-pass"]),
        ]
        remaining=[]
        for index,(source,markers) in enumerate(samples):
            result=redact(source)
            if any(marker in result for marker in markers):
                remaining.append(index)
        print("Synthetic credential formats surviving production redaction:",remaining)
        self.assertEqual(remaining,[], "structured headers or schemeless proxy credentials survive redaction")
if __name__=="__main__":unittest.main(verbosity=2)

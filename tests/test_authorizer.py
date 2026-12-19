"""Unit tests for the API key authorizer. No AWS calls are made: Secrets Manager is replaced with a fake."""
import os
import sys
import types
import unittest
from pathlib import Path

secret_store = {"value": "correct-key-123"}


class _FakeSecrets:
    def get_secret_value(self, SecretId):
        if secret_store["value"] is None:
            raise RuntimeError("secret unavailable")
        return {"SecretString": secret_store["value"]}


# Reuse a fake boto3 if another test file already installed one, and add a client to it.
fake_boto3 = sys.modules.get("boto3") or types.ModuleType("boto3")
sys.modules["boto3"] = fake_boto3

os.environ["API_KEY_SECRET_ARN"] = "arn:test-api-key"
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "src"))
import authorizer  # noqa: E402


def event_with(key=None):
    headers = {"content-type": "application/json"}
    if key is not None:
        headers["x-api-key"] = key
    return {"headers": headers}


class AuthorizerTests(unittest.TestCase):
    def setUp(self):
        secret_store["value"] = "correct-key-123"
        authorizer._api_key_cache = None
        authorizer._api_key_fetched_at = 0.0
        authorizer.boto3.client = lambda name: _FakeSecrets()

    def test_correct_key_allowed(self):
        self.assertEqual(authorizer.lambda_handler(event_with("correct-key-123"), None), {"isAuthorized": True})

    def test_wrong_key_refused(self):
        self.assertEqual(authorizer.lambda_handler(event_with("wrong-key"), None), {"isAuthorized": False})

    def test_missing_key_refused(self):
        self.assertEqual(authorizer.lambda_handler(event_with(None), None), {"isAuthorized": False})

    def test_empty_key_refused(self):
        self.assertEqual(authorizer.lambda_handler(event_with(""), None), {"isAuthorized": False})

    def test_no_headers_refused(self):
        self.assertEqual(authorizer.lambda_handler({}, None), {"isAuthorized": False})

    def test_secret_error_fails_closed(self):
        secret_store["value"] = None
        self.assertEqual(authorizer.lambda_handler(event_with("correct-key-123"), None), {"isAuthorized": False})

    def test_secret_stored_as_json(self):
        secret_store["value"] = '{"API_KEY": "correct-key-123"}'
        self.assertEqual(authorizer.lambda_handler(event_with("correct-key-123"), None), {"isAuthorized": True})

    def test_key_never_logged(self):
        import io
        from contextlib import redirect_stdout

        output = io.StringIO()
        with redirect_stdout(output):
            authorizer.lambda_handler(event_with("wrong-key"), None)
        self.assertNotIn("correct-key-123", output.getvalue())
        self.assertNotIn("wrong-key", output.getvalue())

    def test_new_key_used_after_cache_expires(self):
        # First request reads the old key from the safe and remembers it.
        self.assertEqual(authorizer.lambda_handler(event_with("correct-key-123"), None), {"isAuthorized": True})
        # The key is changed (rotated) in Secrets Manager.
        secret_store["value"] = "new-key-456"
        # Straight away, the remembered old key is still used.
        self.assertEqual(authorizer.lambda_handler(event_with("new-key-456"), None), {"isAuthorized": False})
        # Pretend more than CACHE_SECONDS have passed: the safe is read again and only the new key works.
        authorizer._api_key_fetched_at -= authorizer.CACHE_SECONDS + 1
        self.assertEqual(authorizer.lambda_handler(event_with("new-key-456"), None), {"isAuthorized": True})
        self.assertEqual(authorizer.lambda_handler(event_with("correct-key-123"), None), {"isAuthorized": False})


if __name__ == "__main__":
    unittest.main()
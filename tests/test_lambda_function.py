"""Unit tests for the triage Lambda. No AWS or OpenAI calls are made: both are replaced with fakes."""
import io
import json
import os
import sys
import types
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

# ---- Fake boto3, installed before the Lambda code is imported ----
saved_items = []
secret_store = {"value": '{"OPENAI_API_KEY": "sk-test"}'}


class _FakeTable:
    def put_item(self, Item):
        saved_items.append(Item)


class _FakeResource:
    def Table(self, name):
        return _FakeTable()


class _FakeSecrets:
    def get_secret_value(self, SecretId):
        return {"SecretString": secret_store["value"]}


fake_boto3 = types.ModuleType("boto3")
fake_boto3.resource = lambda name: _FakeResource()
fake_boto3.client = lambda name: _FakeSecrets()
sys.modules["boto3"] = fake_boto3

os.environ.update(
    TABLE_NAME="test-table",
    AI_PROVIDER="openai",
    AI_MODEL="test-model",
    OPENAI_SECRET_ARN="arn:test",
)
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "src"))
import lambda_function as lf  # noqa: E402


class _FakeHttpReply(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


def openai_reply(content):
    """Build what OpenAI's API would send back, with the model's answer inside."""
    body = {"choices": [{"message": {"content": content}}]}
    return _FakeHttpReply(json.dumps(body).encode("utf-8"))


def request(body):
    return {"body": json.dumps(body)}


GOOD_TICKET = {"name": "Test User", "email": "test@example.com", "issue": "I can't log in to Outlook"}


class LambdaTests(unittest.TestCase):
    def setUp(self):
        saved_items.clear()
        secret_store["value"] = '{"OPENAI_API_KEY": "sk-test"}'
        lf._openai_key_cache = None
        lf.AI_PROVIDER = "openai"

    def ticket_from(self, response):
        return json.loads(response["body"])["ticket"]

    # ---- Validation ----
    def test_missing_fields_rejected(self):
        response = lf.lambda_handler(request({"name": "Test User"}), None)
        self.assertEqual(response["statusCode"], 400)
        self.assertIn("email, issue", response["body"])
        self.assertEqual(saved_items, [])

    def test_invalid_json_rejected(self):
        response = lf.lambda_handler({"body": "not json"}, None)
        self.assertEqual(response["statusCode"], 400)

    def test_issue_too_long_rejected(self):
        body = dict(GOOD_TICKET, issue="x" * 2001)
        response = lf.lambda_handler(request(body), None)
        self.assertEqual(response["statusCode"], 400)

    # ---- AI triage ----
    @mock.patch("urllib.request.urlopen")
    def test_ai_result_is_saved(self, urlopen):
        urlopen.return_value = openai_reply(
            '{"category": "email", "urgency": "high", "suggested_steps": ["Reset password"]}'
        )
        response = lf.lambda_handler(request(GOOD_TICKET), None)
        ticket = self.ticket_from(response)
        self.assertEqual(response["statusCode"], 201)
        self.assertEqual(ticket["category"], "email")
        self.assertEqual(ticket["urgency"], "high")
        self.assertEqual(ticket["triage_status"], "ok")
        self.assertEqual(len(saved_items), 1)

    @mock.patch("urllib.request.urlopen")
    def test_unexpected_ai_values_are_cleaned(self, urlopen):
        urlopen.return_value = openai_reply(
            '{"category": "aliens", "urgency": "URGENT!!", "suggested_steps": ["a", "b", "c", "d"]}'
        )
        ticket = self.ticket_from(lf.lambda_handler(request(GOOD_TICKET), None))
        self.assertEqual(ticket["category"], "other")
        self.assertEqual(ticket["urgency"], "medium")
        self.assertEqual(len(ticket["suggested_steps"]), 3)

    @mock.patch("urllib.request.urlopen")
    def test_ai_failure_still_saves_ticket(self, urlopen):
        urlopen.side_effect = TimeoutError()
        response = lf.lambda_handler(request(GOOD_TICKET), None)
        ticket = self.ticket_from(response)
        self.assertEqual(response["statusCode"], 201)
        self.assertEqual(ticket["category"], "unclassified")
        self.assertEqual(ticket["triage_status"], "failed")
        self.assertEqual(len(saved_items), 1)

    @mock.patch("urllib.request.urlopen")
    def test_ai_http_error_still_saves_ticket(self, urlopen):
        urlopen.side_effect = urllib.error.HTTPError(
            "https://api.openai.com", 401, "Unauthorized", {}, io.BytesIO(b'{"error": {"message": "bad key"}}')
        )
        ticket = self.ticket_from(lf.lambda_handler(request(GOOD_TICKET), None))
        self.assertEqual(ticket["triage_status"], "failed")

    @mock.patch("urllib.request.urlopen")
    def test_only_issue_text_is_sent_to_ai(self, urlopen):
        urlopen.return_value = openai_reply('{"category": "email", "urgency": "low", "suggested_steps": []}')
        lf.lambda_handler(request(GOOD_TICKET), None)
        sent = urlopen.call_args[0][0].data.decode("utf-8")
        self.assertNotIn("test@example.com", sent)
        self.assertNotIn("Test User", sent)

    def test_ai_switched_off(self):
        lf.AI_PROVIDER = "none"
        ticket = self.ticket_from(lf.lambda_handler(request(GOOD_TICKET), None))
        self.assertEqual(ticket["triage_status"], "skipped")

    # ---- Secret parsing ----
    def test_secret_formats_are_understood(self):
        for stored in ['{"OPENAI_API_KEY": "sk-1"}', '{"openai_api_key": "sk-1"}', "sk-1", '"sk-1"']:
            with self.subTest(stored=stored):
                secret_store["value"] = stored
                lf._openai_key_cache = None
                self.assertEqual(lf._get_openai_key(), "sk-1")


if __name__ == "__main__":
    unittest.main()
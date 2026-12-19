"""API key check for the help desk API.

API Gateway calls this function before every POST /tickets request.
It compares the caller's x-api-key header with the key stored in Secrets Manager
and answers only {"isAuthorized": true} or {"isAuthorized": false}.
The key itself is never logged.
"""
import hmac
import json
import os
import time

import boto3

API_KEY_SECRET_ARN = os.environ.get("API_KEY_SECRET_ARN", "")

# How long to remember the key before checking the safe again.
# Short enough that a changed (rotated) key takes effect within a few minutes,
# long enough that we don't pay to read the secret on every request.
CACHE_SECONDS = 300

_api_key_cache = None
_api_key_fetched_at = 0.0


def _get_api_key():
    """Fetch the API key from Secrets Manager, then reuse it for up to CACHE_SECONDS."""
    global _api_key_cache, _api_key_fetched_at
    if _api_key_cache is None or time.monotonic() - _api_key_fetched_at > CACHE_SECONDS:
        secret = boto3.client("secretsmanager").get_secret_value(SecretId=API_KEY_SECRET_ARN)
        value = secret["SecretString"].strip()
        try:
            data = json.loads(value)
        except ValueError:
            data = None  # plain text: this is the key
        if isinstance(data, dict):
            # Accept API_KEY in any letter case, or a secret with a single key/value pair.
            matches = [v for k, v in data.items() if k.strip().upper() == "API_KEY"]
            if not matches and len(data) == 1:
                matches = list(data.values())
            if not matches:
                raise KeyError("Secret has no API_KEY entry")
            value = str(matches[0])
        _api_key_cache = value.strip().strip('"')
        _api_key_fetched_at = time.monotonic()
    return _api_key_cache


def lambda_handler(event, context):
    headers = event.get("headers") or {}
    # API Gateway HTTP APIs send header names in lower case.
    supplied = str(headers.get("x-api-key", ""))

    try:
        expected = _get_api_key()
    except Exception as error:  # fail closed: if the key can't be read, nobody gets in
        print(json.dumps({"level": "ERROR", "message": "Could not read API key secret", "error": type(error).__name__}))
        return {"isAuthorized": False}

    # compare_digest takes the same time whether the first or last character is wrong,
    # so an attacker can't guess the key one character at a time from response times.
    allowed = bool(supplied) and bool(expected) and hmac.compare_digest(supplied.encode(), expected.encode())

    if not allowed:
        print(json.dumps({"level": "WARN", "message": "Request refused: missing or wrong API key"}))
    return {"isAuthorized": allowed}
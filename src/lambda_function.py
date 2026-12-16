import json
import os
import urllib.error
import urllib.request
import uuid
from datetime import datetime, timezone

import boto3

TABLE_NAME = os.environ["TABLE_NAME"]
AI_PROVIDER = os.environ.get("AI_PROVIDER", "none").lower()  # openai, bedrock or none
AI_MODEL = os.environ.get("AI_MODEL", "")
OPENAI_SECRET_ARN = os.environ.get("OPENAI_SECRET_ARN", "")
AI_TIMEOUT_SECONDS = float(os.environ.get("AI_TIMEOUT_SECONDS", "8"))

table = boto3.resource("dynamodb").Table(TABLE_NAME)

REQUIRED_FIELDS = ("name", "email", "issue")
MAX_ISSUE_LENGTH = 2000
CATEGORIES = ("email", "access", "hardware", "software", "network", "printer", "other")
URGENCIES = ("low", "medium", "high", "critical")

SYSTEM_PROMPT = (
    "You are an IT help desk triage assistant. Read the user's IT issue and reply with JSON only, "
    "using exactly these keys: "
    '"category" (one of: ' + ", ".join(CATEGORIES) + "), "
    '"urgency" (one of: ' + ", ".join(URGENCIES) + "), "
    '"suggested_steps" (a list of 1 to 3 short first-line fix steps the user can try). '
    "Rate urgency using these rules: "
    "critical = many people or a core business system cannot work at all; "
    "high = one person cannot do their main work, or a possible security issue; "
    "medium = one person is slowed down but has a workaround; "
    "low = a minor annoyance, cosmetic issue or general question. "
    "If unsure between two levels, choose the lower one. "
    "Never ask for passwords or personal data in the steps."
)

_openai_key_cache = None


def _response(status_code, body):
    """Build the reply API Gateway sends back to the caller."""
    return {
        "statusCode": status_code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body),
    }


def _get_openai_key():
    """Fetch the OpenAI key from Secrets Manager once, then reuse it while Lambda stays warm."""
    global _openai_key_cache
    if _openai_key_cache is None:
        secret = boto3.client("secretsmanager").get_secret_value(SecretId=OPENAI_SECRET_ARN)
        value = secret["SecretString"].strip()
        for _ in range(2):  # also handles a JSON value pasted inside the secret by mistake
            try:
                data = json.loads(value)
            except ValueError:
                break  # plain text: this is the key
            if not isinstance(data, dict):
                break
            # Accept OPENAI_API_KEY in any letter case, or a secret with a single key/value pair.
            matches = [v for k, v in data.items() if k.strip().upper() == "OPENAI_API_KEY"]
            if not matches and len(data) == 1:
                matches = list(data.values())
            if not matches:
                raise KeyError("Secret has no OPENAI_API_KEY entry")
            value = str(matches[0]).strip()
        _openai_key_cache = value.strip().strip('"')
    return _openai_key_cache


def _ask_openai(issue):
    payload = {
        "model": AI_MODEL,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": issue},
        ],
        "response_format": {"type": "json_object"},
        "max_tokens": 300,
    }
    request = urllib.request.Request(
        "https://api.openai.com/v1/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {_get_openai_key()}",
        },
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=AI_TIMEOUT_SECONDS) as reply:
        result = json.loads(reply.read().decode("utf-8"))
    return result["choices"][0]["message"]["content"]


def _ask_bedrock(issue):
    reply = boto3.client("bedrock-runtime").converse(
        modelId=AI_MODEL,
        system=[{"text": SYSTEM_PROMPT}],
        messages=[{"role": "user", "content": [{"text": issue}]}],
        inferenceConfig={"maxTokens": 300},
    )
    return reply["output"]["message"]["content"][0]["text"]


def _clean_triage(raw_text):
    """Turn the model's reply into safe, predictable values. Anything odd falls back to defaults."""
    text = raw_text.strip()
    if text.startswith("```"):
        text = text.strip("`")
        text = text[text.find("{"):]
    data = json.loads(text[text.find("{"): text.rfind("}") + 1])

    category = str(data.get("category", "")).lower().strip()
    urgency = str(data.get("urgency", "")).lower().strip()
    steps = data.get("suggested_steps", [])
    if not isinstance(steps, list):
        steps = [str(steps)]
    steps = [str(s).strip()[:300] for s in steps if str(s).strip()][:3]

    return {
        "category": category if category in CATEGORIES else "other",
        "urgency": urgency if urgency in URGENCIES else "medium",
        "suggested_steps": steps,
    }


def triage_issue(issue):
    """Ask the AI to triage the issue. Never raises: on any failure the ticket stays unclassified."""
    unclassified = {
        "category": "unclassified",
        "urgency": "unrated",
        "suggested_steps": [],
        "triage_status": "skipped",
    }
    if AI_PROVIDER not in ("openai", "bedrock") or not AI_MODEL:
        return unclassified
    try:
        raw = _ask_openai(issue) if AI_PROVIDER == "openai" else _ask_bedrock(issue)
        result = _clean_triage(raw)
        result["triage_status"] = "ok"
        return result
    except Exception as error:  # AI is a bonus, not a dependency
        log = {"level": "WARN", "message": "AI triage failed", "error": type(error).__name__}
        if isinstance(error, urllib.error.HTTPError):
            log["http_status"] = error.code
            try:
                log["detail"] = json.loads(error.read().decode("utf-8"))["error"]["message"][:300]
            except Exception:
                pass
        else:
            log["detail"] = str(error)[:300]
        print(json.dumps(log))
        unclassified["triage_status"] = "failed"
        return unclassified


def lambda_handler(event, context):
    # 1. Read the request. API Gateway sends the body as a text string.
    try:
        data = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _response(400, {"error": "Body must be valid JSON"})

    if not isinstance(data, dict):
        return _response(400, {"error": "Body must be a JSON object"})

    # 2. Check the required fields are there and not empty.
    missing = [f for f in REQUIRED_FIELDS if not str(data.get(f, "")).strip()]
    if missing:
        return _response(400, {"error": f"Missing fields: {', '.join(missing)}"})

    issue = str(data["issue"]).strip()
    if len(issue) > MAX_ISSUE_LENGTH:
        return _response(400, {"error": f"Issue must be {MAX_ISSUE_LENGTH} characters or fewer"})

    # 3. Triage with AI. Only the issue text is sent, never the name or email.
    triage = triage_issue(issue)

    # 4. Build the ticket.
    ticket = {
        "ticket_id": str(uuid.uuid4()),
        "created_at": datetime.now(timezone.utc).isoformat(),
        "name": str(data["name"]).strip(),
        "email": str(data["email"]).strip(),
        "issue": issue,
        "status": "open",
        "category": triage["category"],
        "urgency": triage["urgency"],
        "suggested_steps": triage["suggested_steps"],
        "triage_status": triage["triage_status"],
        "ai_provider": AI_PROVIDER,
    }

    # 5. Save it to DynamoDB.
    table.put_item(Item=ticket)

    # 6. Reply with the new ticket.
    return _response(201, {"message": "Ticket created", "ticket": ticket})
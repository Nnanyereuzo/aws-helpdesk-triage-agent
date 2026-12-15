import json
import os
import uuid
from datetime import datetime, timezone

import boto3

TABLE_NAME = os.environ["TABLE_NAME"]
table = boto3.resource("dynamodb").Table(TABLE_NAME)

REQUIRED_FIELDS = ("name", "email", "issue")
MAX_ISSUE_LENGTH = 2000


def _response(status_code, body):
    """Build the reply API Gateway sends back to the caller."""
    return {
        "statusCode": status_code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body),
    }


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

    # 3. Build the ticket. Category and urgency get filled in by the AI in Phase 3.
    ticket = {
        "ticket_id": str(uuid.uuid4()),
        "created_at": datetime.now(timezone.utc).isoformat(),
        "name": str(data["name"]).strip(),
        "email": str(data["email"]).strip(),
        "issue": issue,
        "status": "open",
        "category": "unclassified",
        "urgency": "unrated",
    }

    # 4. Save it to DynamoDB.
    table.put_item(Item=ticket)

    # 5. Reply with the new ticket.
    return _response(201, {"message": "Ticket created", "ticket": ticket})
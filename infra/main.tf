data "aws_caller_identity" "current" {}

locals {
  name = "${var.project}-${var.environment}"

  # Permissions boundary, made by hand in IAM: the most any role created here could ever be allowed to do.
  boundary_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/${var.project}-lambda-boundary"
}

# Look up the hand-made secrets by name. This reads their ARNs only, never the keys themselves.
data "aws_secretsmanager_secret" "openai" {
  name = var.openai_secret_name
}

data "aws_secretsmanager_secret" "api_key" {
  name = var.api_key_secret_name
}

# ---------- DynamoDB: the ticket store ----------

resource "aws_dynamodb_table" "tickets" {
  #checkov:skip=CKV_AWS_119:Encrypted at rest with an AWS-owned key. A customer-managed KMS key adds cost and key management this practice build does not need.
  name         = "helpdesk-tickets-${var.environment}"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "ticket_id"

  attribute {
    name = "ticket_id"
    type = "S"
  }

  # Restore the table to any second in the last 35 days if data is lost or damaged.
  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }
}

# ---------- IAM: least-privilege role for Lambda ----------

# Who may use the role: only the Lambda service.
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda" {
  name                 = "${local.name}-role"
  assume_role_policy   = data.aws_iam_policy_document.lambda_assume.json
  permissions_boundary = local.boundary_arn
}

# What the role may do: narrow permissions, each tied to one resource where AWS allows it.
data "aws_iam_policy_document" "lambda_permissions" {
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.lambda.arn}:*"]
  }

  statement {
    sid       = "WriteTicketsOnly"
    actions   = ["dynamodb:PutItem", "dynamodb:GetItem"]
    resources = [aws_dynamodb_table.tickets.arn]
  }

  statement {
    sid       = "ReadOpenAIKeyOnly"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [data.aws_secretsmanager_secret.openai.arn]
  }

  # X-Ray does not support limiting these two actions to one resource, so "*" is required here.
  statement {
    sid       = "SendTraces"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "lambda" {
  name   = "${local.name}-permissions"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_permissions.json
}

# ---------- Lambda: the triage function ----------

# Zip the code in src/ so Lambda can run it. A new zip is made whenever the code changes.
data "archive_file" "lambda" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/build/lambda.zip"
  excludes    = [".gitkeep", "__pycache__"]
}

# Created before the function, so logs have a retention period from day one.
resource "aws_cloudwatch_log_group" "lambda" {
  #checkov:skip=CKV_AWS_158:CloudWatch Logs are already encrypted at rest by AWS. These logs hold no keys or ticket text, so a customer-managed KMS key is not needed.
  #checkov:skip=CKV_AWS_338:Kept for 30 days on purpose. Long enough to investigate incidents, without holding personal data (such as IP addresses in the access logs) longer than needed.
  name              = "/aws/lambda/${local.name}"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "triage" {
  #checkov:skip=CKV_AWS_115:API Gateway throttling (5 requests a second, burst 10) already caps how often this runs.
  #checkov:skip=CKV_AWS_116:A dead letter queue only applies to background (async) calls. This function is called live by API Gateway and errors go straight back to the caller.
  #checkov:skip=CKV_AWS_117:No private resources to reach, so no VPC. All services used are AWS-managed and access is controlled by IAM.
  #checkov:skip=CKV_AWS_272:Code only reaches AWS through the reviewed GitHub Actions pipeline with a manual approval step.
  #checkov:skip=CKV_AWS_173:Environment variables hold only names and ARNs, no secrets. Secrets are kept in Secrets Manager.
  function_name    = local.name
  role             = aws_iam_role.lambda.arn
  runtime          = var.lambda_runtime
  architectures    = ["arm64"]
  handler          = "lambda_function.lambda_handler"
  filename         = data.archive_file.lambda.output_path
  source_code_hash = data.archive_file.lambda.output_base64sha256
  timeout          = var.lambda_timeout_seconds
  memory_size      = 128

  # X-Ray tracing: records every run of the function, how long it took and whether it failed.
  tracing_config {
    mode = "Active"
  }

  environment {
    variables = {
      TABLE_NAME         = aws_dynamodb_table.tickets.name
      AI_PROVIDER        = var.ai_provider
      AI_MODEL           = var.ai_model
      AI_TIMEOUT_SECONDS = tostring(var.ai_timeout_seconds)
      OPENAI_SECRET_ARN  = data.aws_secretsmanager_secret.openai.arn
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.lambda,
    aws_iam_role_policy.lambda,
  ]
}

# ---------- API Gateway: the front door ----------

resource "aws_apigatewayv2_api" "http" {
  name          = "${local.name}-api"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "lambda" {
  api_id                 = aws_apigatewayv2_api.http.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.triage.invoke_arn
  payload_format_version = "2.0"
}

# Only POST /tickets is accepted. Anything else gets a 404 and never reaches Lambda.
# Every request must pass the API key check first (see the authorizer section below).
resource "aws_apigatewayv2_route" "post_tickets" {
  api_id             = aws_apigatewayv2_api.http.id
  route_key          = "POST /tickets"
  target             = "integrations/${aws_apigatewayv2_integration.lambda.id}"
  authorization_type = "CUSTOM"
  authorizer_id      = aws_apigatewayv2_authorizer.api_key.id
}

# Access logs: one line per request, so we can see who called the API, when, and what happened.
resource "aws_cloudwatch_log_group" "api_access" {
  #checkov:skip=CKV_AWS_158:CloudWatch Logs are already encrypted at rest by AWS. These logs hold no keys or ticket text, so a customer-managed KMS key is not needed.
  #checkov:skip=CKV_AWS_338:Kept for 30 days on purpose. Long enough to investigate incidents, without holding personal data (such as IP addresses in the access logs) longer than needed.
  name              = "/aws/apigateway/${local.name}-access"
  retention_in_days = var.log_retention_days
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.http.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = var.throttle_rate_limit
    throttling_burst_limit = var.throttle_burst_limit
  }

  # Each request is written as one JSON line. No request bodies or headers are logged,
  # so ticket text and the API key never appear here.
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access.arn

    format = jsonencode({
      requestId        = "$context.requestId"
      requestTime      = "$context.requestTime"
      sourceIp         = "$context.identity.sourceIp"
      httpMethod       = "$context.httpMethod"
      routeKey         = "$context.routeKey"
      status           = "$context.status"
      responseLength   = "$context.responseLength"
      latencyMs        = "$context.responseLatency"
      authorizerError  = "$context.authorizer.error"
      integrationError = "$context.integrationErrorMessage"
    })
  }
}

# Resource-based policy: only this API, on this route, may invoke the function.
resource "aws_lambda_permission" "api_gateway" {
  statement_id  = "AllowInvokeFromHttpApi"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.triage.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http.execution_arn}/*/POST/tickets"
}

# ---------- API key check: a small Lambda authorizer ----------

# Its own role, separate from the triage function: it can only write its logs and read the API key.
resource "aws_iam_role" "authorizer" {
  name                 = "${local.name}-authorizer-role"
  assume_role_policy   = data.aws_iam_policy_document.lambda_assume.json
  permissions_boundary = local.boundary_arn
}

data "aws_iam_policy_document" "authorizer_permissions" {
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.authorizer.arn}:*"]
  }

  statement {
    sid       = "ReadApiKeyOnly"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [data.aws_secretsmanager_secret.api_key.arn]
  }

  # X-Ray does not support limiting these two actions to one resource, so "*" is required here.
  statement {
    sid       = "SendTraces"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "authorizer" {
  name   = "${local.name}-authorizer-permissions"
  role   = aws_iam_role.authorizer.id
  policy = data.aws_iam_policy_document.authorizer_permissions.json
}

resource "aws_cloudwatch_log_group" "authorizer" {
  #checkov:skip=CKV_AWS_158:CloudWatch Logs are already encrypted at rest by AWS. These logs hold no keys or ticket text, so a customer-managed KMS key is not needed.
  #checkov:skip=CKV_AWS_338:Kept for 30 days on purpose. Long enough to investigate incidents, without holding personal data (such as IP addresses in the access logs) longer than needed.
  name              = "/aws/lambda/${local.name}-authorizer"
  retention_in_days = var.log_retention_days
}

# Same code package as the triage function, different handler file (src/authorizer.py).
resource "aws_lambda_function" "authorizer" {
  #checkov:skip=CKV_AWS_115:API Gateway throttling (5 requests a second, burst 10) already caps how often this runs.
  #checkov:skip=CKV_AWS_116:A dead letter queue only applies to background (async) calls. This function is called live by API Gateway and errors go straight back to the caller.
  #checkov:skip=CKV_AWS_117:No private resources to reach, so no VPC. All services used are AWS-managed and access is controlled by IAM.
  #checkov:skip=CKV_AWS_272:Code only reaches AWS through the reviewed GitHub Actions pipeline with a manual approval step.
  #checkov:skip=CKV_AWS_173:Environment variables hold only names and ARNs, no secrets. Secrets are kept in Secrets Manager.
  function_name    = "${local.name}-authorizer"
  role             = aws_iam_role.authorizer.arn
  runtime          = var.lambda_runtime
  architectures    = ["arm64"]
  handler          = "authorizer.lambda_handler"
  filename         = data.archive_file.lambda.output_path
  source_code_hash = data.archive_file.lambda.output_base64sha256
  timeout          = 5
  memory_size      = 128

  # X-Ray tracing: records every run of the function, how long it took and whether it failed.
  tracing_config {
    mode = "Active"
  }

  environment {
    variables = {
      API_KEY_SECRET_ARN = data.aws_secretsmanager_secret.api_key.arn
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.authorizer,
    aws_iam_role_policy.authorizer,
  ]
}

# API Gateway asks the authorizer "is this request allowed?" before calling the triage function.
# No x-api-key header at all: API Gateway answers 401 without even calling the authorizer.
# Wrong key: the authorizer says no and API Gateway answers 403.
# A yes or no is remembered for 5 minutes per key, so the authorizer isn't called on every request.
resource "aws_apigatewayv2_authorizer" "api_key" {
  api_id                            = aws_apigatewayv2_api.http.id
  name                              = "${local.name}-api-key"
  authorizer_type                   = "REQUEST"
  authorizer_uri                    = aws_lambda_function.authorizer.invoke_arn
  authorizer_payload_format_version = "2.0"
  enable_simple_responses           = true
  identity_sources                  = ["$request.header.x-api-key"]
  authorizer_result_ttl_in_seconds  = 300
}

# Resource-based policy: only this API's authorizer may invoke the authorizer function.
resource "aws_lambda_permission" "api_gateway_authorizer" {
  statement_id  = "AllowInvokeFromHttpApiAuthorizer"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.authorizer.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http.execution_arn}/authorizers/${aws_apigatewayv2_authorizer.api_key.id}"
}
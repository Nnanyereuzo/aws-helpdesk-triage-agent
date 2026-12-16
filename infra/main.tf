locals {
  name = "${var.project}-${var.environment}"
}

# Look up the hand-made secret by name. This reads its ARN only, never the key itself.
data "aws_secretsmanager_secret" "openai" {
  name = var.openai_secret_name
}

# ---------- DynamoDB: the ticket store ----------

resource "aws_dynamodb_table" "tickets" {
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
  name               = "${local.name}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

# What the role may do: three narrow permissions, each tied to one resource.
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
  name              = "/aws/lambda/${local.name}"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "triage" {
  function_name    = local.name
  role             = aws_iam_role.lambda.arn
  runtime          = var.lambda_runtime
  architectures    = ["arm64"]
  handler          = "lambda_function.lambda_handler"
  filename         = data.archive_file.lambda.output_path
  source_code_hash = data.archive_file.lambda.output_base64sha256
  timeout          = var.lambda_timeout_seconds
  memory_size      = 128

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
resource "aws_apigatewayv2_route" "post_tickets" {
  api_id    = aws_apigatewayv2_api.http.id
  route_key = "POST /tickets"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.http.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = var.throttle_rate_limit
    throttling_burst_limit = var.throttle_burst_limit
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
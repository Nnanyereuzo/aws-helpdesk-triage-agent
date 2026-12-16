# The public URL for creating tickets.
# Marked sensitive so it never shows in pipeline logs (the repo is public).
# To see it in CloudShell: terraform output -raw tickets_url
output "tickets_url" {
  description = "POST endpoint for new tickets"
  value       = "${aws_apigatewayv2_api.http.api_endpoint}/tickets"
  sensitive   = true
}

output "lambda_function_name" {
  description = "Name of the triage Lambda function"
  value       = aws_lambda_function.triage.function_name
}

output "dynamodb_table_name" {
  description = "Name of the tickets table"
  value       = aws_dynamodb_table.tickets.name
}

output "lambda_role_name" {
  description = "Name of the Lambda execution role"
  value       = aws_iam_role.lambda.name
}
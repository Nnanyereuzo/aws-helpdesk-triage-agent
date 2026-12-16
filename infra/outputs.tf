output "tickets_url" {
  description = "Send POST requests here to create a ticket. Keep it private until auth is added."
  value       = "${aws_apigatewayv2_api.http.api_endpoint}/tickets"
}

output "lambda_function_name" {
  value = aws_lambda_function.triage.function_name
}

output "dynamodb_table_name" {
  value = aws_dynamodb_table.tickets.name
}

output "lambda_role_name" {
  value = aws_iam_role.lambda.name
}
variable "region" {
  description = "AWS region to deploy into. The free plan locks this project to Stockholm."
  type        = string
  default     = "eu-north-1"
}

variable "project" {
  description = "Short project name, used in resource names and tags."
  type        = string
  default     = "helpdesk-triage"
}

variable "environment" {
  description = "Environment name, added to resource names (for example dev or prod)."
  type        = string
  default     = "dev"
}

variable "lambda_runtime" {
  description = "Python runtime for the Lambda function."
  type        = string
  default     = "python3.13"
}

variable "lambda_timeout_seconds" {
  description = "How long Lambda may run before it's stopped. Must be longer than the AI timeout."
  type        = number
  default     = 15
}

variable "ai_provider" {
  description = "Which AI to use: openai, bedrock or none."
  type        = string
  default     = "openai"

  validation {
    condition     = contains(["openai", "bedrock", "none"], var.ai_provider)
    error_message = "ai_provider must be openai, bedrock or none."
  }
}

variable "ai_model" {
  description = "Model name for the chosen AI provider."
  type        = string
  default     = "gpt-4o-mini"
}

variable "ai_timeout_seconds" {
  description = "How long to wait for the AI before saving the ticket as unclassified."
  type        = number
  default     = 8
}

variable "openai_secret_name" {
  description = "Name of the Secrets Manager secret holding the OpenAI key. Created by hand, not by Terraform, so the key never lands in state."
  type        = string
  default     = "helpdesk-triage/openai-api-key"
}

variable "throttle_rate_limit" {
  description = "Steady requests per second allowed by API Gateway."
  type        = number
  default     = 5
}

variable "throttle_burst_limit" {
  description = "Short burst of requests allowed above the steady rate."
  type        = number
  default     = 10
}

variable "log_retention_days" {
  description = "How long to keep Lambda logs in CloudWatch."
  type        = number
  default     = 14
}
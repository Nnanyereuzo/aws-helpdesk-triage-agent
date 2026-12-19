variable "region" {
  description = "AWS region for all resources"
  type        = string
  default     = "eu-north-1"
}

variable "project" {
  description = "Project name, used in resource names and tags"
  type        = string
  default     = "helpdesk-triage"
}

variable "environment" {
  description = "Environment name, added to the end of resource names"
  type        = string
  default     = "dev"
}

variable "lambda_runtime" {
  description = "Python runtime for the Lambda functions"
  type        = string
  default     = "python3.13"
}

variable "lambda_timeout_seconds" {
  description = "Maximum run time for the triage Lambda function"
  type        = number
  default     = 15
}

variable "ai_provider" {
  description = "Which AI to use for triage: openai, bedrock or none"
  type        = string
  default     = "openai"

  validation {
    condition     = contains(["openai", "bedrock", "none"], var.ai_provider)
    error_message = "ai_provider must be openai, bedrock or none."
  }
}

variable "ai_model" {
  description = "AI model used for triage"
  type        = string
  default     = "gpt-4o-mini"
}

variable "ai_timeout_seconds" {
  description = "How long to wait for the AI before giving up"
  type        = number
  default     = 8
}

variable "openai_secret_name" {
  description = "Name of the Secrets Manager secret holding the OpenAI API key"
  type        = string
  default     = "helpdesk-triage/openai-api-key"
}

variable "api_key_secret_name" {
  description = "Name of the Secrets Manager secret holding the key callers must send in the x-api-key header"
  type        = string
  default     = "helpdesk-triage/api-key"
}

variable "throttle_rate_limit" {
  description = "Average requests per second allowed on the API"
  type        = number
  default     = 5
}

variable "throttle_burst_limit" {
  description = "Short burst of requests allowed on the API"
  type        = number
  default     = 10
}

variable "log_retention_days" {
  description = "How many days to keep Lambda logs (30 gives time to investigate incidents)"
  type        = number
  default     = 30
}
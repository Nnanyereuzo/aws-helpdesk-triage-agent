terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 7.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }
}

# Remote state: encrypted, versioned S3 bucket created by hand (the one bootstrap step).
# use_lockfile turns on S3-native state locking, so two runs can't change state at once.
terraform {
  backend "s3" {
    bucket       = "helpdesk-triage-tfstate-822466071878-eu-north-1-an"
    key          = "helpdesk-triage/dev/terraform.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  # Every resource gets these tags, so it's clear what it belongs to and how it was made.
  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "Terraform"
    }
  }
}
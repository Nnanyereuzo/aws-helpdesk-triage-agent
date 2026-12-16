# IT Help Desk Triage Agent on AWS

An AI agent that triages IT help desk tickets. Someone reports an IT problem, the agent works out what kind of issue it is and how urgent it is, suggests first fix steps, and saves it as a ticket.

I'm building this to practise agentic AI, cloud security and DevOps alongside my Digital Witch Cohort 7 training. I'm doing the AWS setup by hand first so I understand each piece, then rebuilding it all in Terraform with a GitHub Actions pipeline.

![Architecture diagram](docs/architecture.drawio.svg)

Solid = built. Dashed = planned.

## How it works

1. An IT user sends an issue to **API Gateway** (`POST /tickets`).
2. API Gateway invokes a **Lambda** function written in Python.
3. Lambda validates the request, then sends **only the issue text** to the AI model. The person's name and email never leave AWS.
4. The model returns a category, an urgency rating and up to three suggested fix steps. Lambda checks the reply and forces any unexpected values back to safe defaults.
5. Lambda saves the ticket to **DynamoDB**.

If the AI call fails or is slow, the ticket is still saved as "unclassified", so no ticket is lost.

## Example

Request:

```json
{"name": "Test User", "email": "test@example.com", "issue": "The whole office has lost internet and nobody can access the shared drive"}
```

Saved ticket (shortened):

```json
{
  "category": "network",
  "urgency": "critical",
  "suggested_steps": [
    "Check if the internet service provider is experiencing an outage.",
    "Restart the network router and switch.",
    "Ensure all network cables are securely connected."
  ],
  "triage_status": "ok"
}
```

## Urgency rules

| Urgency | Rule |
|---|---|
| critical | Many people or a core business system can't work at all |
| high | One person can't do their main work, or a possible security issue |
| medium | One person is slowed down but has a workaround |
| low | Minor annoyance, cosmetic issue or general question |

The first version of the prompt rated a slow mouse as medium. Adding these rules, plus "if unsure, choose the lower level", fixed it. I re-tested with low, high and critical examples.

## Tech stack

| Area | Tools |
|---|---|
| Compute | AWS Lambda (Python) |
| API | Amazon API Gateway (HTTP API, throttled) |
| AI | OpenAI API now, Amazon Bedrock ready as a config switch |
| Secrets | AWS Secrets Manager |
| Database | Amazon DynamoDB |
| Security | IAM (least privilege), CloudTrail |
| Monitoring | CloudWatch |
| Infrastructure as code | Terraform |
| CI/CD | GitHub Actions, Checkov security scanning |
| Region | eu-north-1 (Stockholm) |

## Security decisions

- MFA on the root user, and day-to-day access through a role with temporary credentials, not the root account.
- No long-lived AWS access keys. I use CloudShell for the command line, and GitHub Actions will use OIDC to get short-lived credentials.
- Least privilege. The console's default gave Lambda a PowerUser role. I replaced it with a custom role that can only write logs, add or read items in one DynamoDB table, and read one secret.
- The OpenAI key lives in Secrets Manager, encrypted, and is fetched at run time. It never appears in code, environment variables or GitHub.
- Data minimisation. Only the issue text goes to the AI, not the person's name or email.
- Safe error logging. Failures log the error type, HTTP status and the provider's message, never the key.
- Throttling on API Gateway (rate 5, burst 10) to limit abuse and cost.
- Secrets stay out of Git. Terraform state, `.tfvars` and `.env` files are in `.gitignore`.
- Cost guardrails. An AWS budget alert, and a monthly spending limit on the OpenAI account.
- Terraform state is protected. It's stored in an S3 bucket with versioning, encryption, public access blocked and state locking turned on.
- Secrets stay out of Terraform state. The OpenAI key was created by hand in Secrets Manager. Terraform only looks up its ARN to grant access, so the key's value never appears in the state file.

## Design choices

- Serverless, no VPC. Every AWS service here is managed and multi-AZ by default, and access is controlled with IAM. A VPC would add NAT or endpoint costs with no security gain for this design. If Lambda needed a private database, I'd move it into private subnets across two AZs and use VPC endpoints.
- Provider-agnostic AI. Bedrock quotas on my new account were set to zero, so I built the AI call around a setting (`AI_PROVIDER`). It uses OpenAI now, and switching to Bedrock is a one-variable change once the quota is approved.
- AI is a bonus, not a dependency. An 8-second timeout on the AI call sits inside a 15-second Lambda timeout, so a slow or failed AI call never loses a ticket.
- DynamoDB on-demand, because each ticket is a simple record and I only pay per request.
- HTTP API rather than REST API, because it's simpler and cheaper and covers routing and throttling.
- Stockholm region (eu-north-1). I planned London for UK data residency, but the free plan locks projects to one region. Data still stays in the EU. In Terraform the region will be a variable, so moving to eu-west-2 is a one-line change.
- Built by hand first, then in Terraform. I clicked each service together to understand it, rebuilt everything as a separate dev environment in Terraform, tested both side by side, then deleted the manual version. All changes now go through code.
- Tighter permissions in code. The Terraform role can only write to its own log group, rather than any log group, and Lambda logs are kept for 14 days instead of forever.

## Deploying with Terraform

The infrastructure lives in `infra/`. I run Terraform from AWS CloudShell, so there are no AWS access keys on my laptop.

```
cd infra
export TF_DATA_DIR=/tmp/tf-helpdesk   # CloudShell's home folder is too small for the AWS provider
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

What gets built: a DynamoDB table with point-in-time recovery, a least-privilege IAM role, the Lambda function (zipped from `src/`), a CloudWatch log group with 14-day retention, and an HTTP API with `POST /tickets` and throttling.

The only manual pieces are the S3 state bucket (it has to exist before Terraform can store state) and the OpenAI secret (so the key never enters Terraform state).

## Project status

- [x] Phase 1: Secure AWS setup (MFA, budget alert, role-based access)
- [x] Phase 2: Basic version (API saves a ticket, no AI yet)
- [x] Phase 3: AI triage (OpenAI via Secrets Manager, Bedrock pending quota approval)
- [x] Phase 4: Rebuild everything in Terraform (remote state in S3 with locking)
- [ ] Phase 5: GitHub Actions pipeline with OIDC and Checkov
- [ ] Phase 6: Hardening and write-up

## Repo structure

```
src/                 Lambda function code
infra/               Terraform
tests/               Tests
docs/                Architecture diagram and notes
.github/workflows/   CI/CD pipeline
```

## Author

Nnanyere Uzoma
[LinkedIn](https://www.linkedin.com/in/nnanyereuzoma) · [Portfolio](https://nnanyere.netlify.app/)
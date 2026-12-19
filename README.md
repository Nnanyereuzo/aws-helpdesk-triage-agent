# IT Help Desk Triage Agent on AWS

An AI agent that triages IT help desk tickets. Someone reports an IT problem, the agent works out what kind of issue it is and how urgent it is, suggests first fix steps, and saves it as a ticket.

I built this to practise agentic AI, cloud security and DevOps alongside my Digital Witch Cohort 7 training. I set up AWS by hand first so I understood each piece, then rebuilt everything in Terraform, deployed it through a GitHub Actions pipeline that logs in to AWS with OIDC, and finished by hardening it: API key authentication, access logs, tracing, a blocking security scan and a permissions boundary.

![Architecture diagram](docs/architecture.drawio.svg)

## How it works

1. An IT user sends an issue to **API Gateway** (`POST /tickets`) with an API key in the `x-api-key` header.
2. API Gateway asks a small **Lambda authorizer** to check the key against the one stored in **Secrets Manager**. No key gets `401`, a wrong key gets `403`, and neither reaches the triage function.
3. With a valid key, API Gateway invokes the triage **Lambda** function written in Python.
4. Lambda validates the request, then sends **only the issue text** to the AI model. The person's name and email never leave AWS.
5. The model returns a category, an urgency rating and up to three suggested fix steps. Lambda checks the reply and forces any unexpected values back to safe defaults.
6. Lambda saves the ticket to **DynamoDB**.
7. Every request is written to an **access log**, and both functions send **X-Ray traces**.

If the AI call fails or is slow, the ticket is still saved as "unclassified", so no ticket is lost.

## Example

Request (sent with the header `x-api-key: <your key>`):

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

The first version of the prompt rated a broken mouse as medium. Adding these rules, plus "if unsure, choose the lower level", fixed it. I re-tested with low, medium, high and critical examples.

## Tech stack

| Area | Tools |
|---|---|
| Compute | AWS Lambda (Python 3.13, arm64): triage function and API key authorizer |
| API | Amazon API Gateway (HTTP API, throttled, Lambda authorizer, access logs) |
| AI | OpenAI API (gpt-4o-mini) now, Amazon Bedrock ready as a config switch |
| Secrets | AWS Secrets Manager |
| Database | Amazon DynamoDB (on-demand, point-in-time recovery) |
| Security | IAM (least privilege, permissions boundary), OIDC, CloudTrail, Checkov (blocking) |
| Monitoring | CloudWatch Logs (30-day retention), API access logs, AWS X-Ray |
| Infrastructure as code | Terraform, remote state in S3 |
| CI/CD | GitHub Actions |
| Testing | Python unittest (19 tests) with fake AWS and fake AI |
| Region | eu-north-1 (Stockholm) |

## Security decisions

- **The API needs a key.** A Lambda authorizer checks the `x-api-key` header against a key in Secrets Manager. It compares in constant time (so the key can't be guessed from response times), fails closed (if the key can't be read, nobody gets in), never logs keys, and re-reads the key every 5 minutes so a rotated key takes effect quickly.
- **Access logs for every request**: time, source IP, route, status, latency and authorizer result. No request bodies or headers are logged, so ticket text and keys never land there.
- **Permissions boundary.** Every role the pipeline creates carries a hand-made boundary policy that caps it at logs, the ticket tables, the project's secrets and X-Ray. The deploy role can only create or change roles with that boundary attached, and has no permission to remove it.
- **Blocking security scan.** Checkov runs on every push and stops the pipeline before anything touches AWS. Rules that don't fit this design are skipped inside the resource they apply to, each with a written reason.
- **MFA on the root user**, and day-to-day access through a role with temporary credentials, not the root account.
- **No long-lived AWS access keys anywhere.** I use CloudShell for the command line, and GitHub Actions gets short-lived credentials through **OIDC**.
- **The deploy role trusts only this repo.** Its trust policy allows only the `main` branch (for plans) and the `dev` environment (for deploys), matched exactly with `StringEquals`.
- **Human approval before every deploy.** The `dev` GitHub environment needs my review, so nothing reaches AWS without someone reading the plan first.
- **Least privilege.** The console's default gave Lambda a PowerUser role. I replaced it with a custom role that can only write its own logs, add or read items in one DynamoDB table, and read one secret. The pipeline's deploy role is limited to this project's resources by name.
- **The OpenAI key lives in Secrets Manager**, encrypted, and is fetched at run time. It never appears in code, environment variables, GitHub or Terraform state (Terraform looks the secret up by name only).
- **Terraform state is protected.** The S3 state bucket has versioning, encryption and public access blocked, and state locking stops two runs changing things at once.
- **Public logs stay clean.** The repo is public, so the API URL is a sensitive Terraform output and shows as `<sensitive>` in pipeline logs.
- **Security scanning.** Checkov scans the Terraform on every push.
- **Data minimisation.** Only the issue text goes to the AI, not the person's name or email.
- **Safe error logging.** Failures log the error type, HTTP status and the provider's message, never the key.
- **Throttling** on API Gateway (rate 5, burst 10) to limit abuse and cost.
- **Secrets stay out of Git.** Terraform state, `.tfvars` and `.env` files are in `.gitignore`.
- **Cost guardrails.** An AWS budget alert, a $20 AWS spend limit, and a monthly spending limit on the OpenAI account.

## Design choices

- **Built by hand first, then Terraform.** Clicking through the console taught me what each setting does. Rebuilding in Terraform made the whole stack repeatable, reviewable and version-controlled, and running `apply` twice changes nothing.
- **Plan, review, then apply exactly that plan.** The pipeline saves the plan and the deploy job applies that saved file, so what I approve is exactly what gets built.
- **Serverless, no VPC.** Every AWS service here is managed and multi-AZ by default, and access is controlled with IAM. A VPC would add NAT or endpoint costs with no security gain for this design. If Lambda needed a private database, I'd move it into private subnets across two AZs and use VPC endpoints.
- **Provider-agnostic AI.** Bedrock quotas on my new account were set to zero, so I built the AI call around a setting (`AI_PROVIDER`). It uses OpenAI now, and switching to Bedrock is a one-variable change once the quota is approved.
- **AI is a bonus, not a dependency.** An 8-second timeout on the AI call sits inside a 15-second Lambda timeout, so a slow or failed AI call never loses a ticket.
- **DynamoDB on-demand**, because each ticket is a simple record and I only pay per request.
- **HTTP API rather than REST API**, because it's simpler and cheaper and covers routing and throttling.
- **Lambda authorizer instead of built-in API keys.** API keys and usage plans are a REST API feature, not available on HTTP APIs. A small authorizer gives the same protection and keeps the cheaper HTTP API.
- **AWS-managed encryption instead of customer-managed KMS keys.** Tables, logs and environment variables are already encrypted at rest by AWS, and nothing sensitive sits in logs or environment variables. Customer-managed keys would add cost and key management, so for a client holding personal data I'd add them.
- **30-day log retention.** Long enough to investigate incidents, short enough not to keep personal data such as IP addresses longer than needed.
- **Stockholm region (eu-north-1).** I planned London for UK data residency, but my account started locked to one region. Data still stays in the EU, and the region is a Terraform variable, so moving to eu-west-2 is a one-line change.

## How deployment works

Every push to `main` that changes the app, the infrastructure, the tests or the pipeline runs this:

```
push to main
   │
   ▼
1. Test and scan       unit tests, terraform fmt + validate, Checkov
   │                   (no AWS access needed)
   ▼
2. Terraform plan      log in to AWS with OIDC, preview changes, save the plan
   │
   ▼
   waits for my approval on the dev environment
   │
   ▼
3. Terraform apply     log in with OIDC again, apply the saved plan
```

First real change through the pipeline: log retention from 14 to 30 days. The plan showed `0 to add, 2 to change, 0 to destroy`. One change was the log group. The other was the Lambda's IAM policy, which Terraform rebuilds with the same rules because it points at the log group. After approval, CloudWatch showed the new retention and a live test ticket still triaged with `triage_status: ok`.

### Calling the API (PowerShell)

```powershell
$url  = "<tickets_url from terraform output>"
$key  = Read-Host "API key"
$body = @{ name = "Test User"; email = "test@example.com"; issue = "Outlook keeps asking for my password" } | ConvertTo-Json
$result = Invoke-RestMethod -Method Post -Uri $url -ContentType "application/json" -Body $body -Headers @{ "x-api-key" = $key }
$result.ticket | Format-List
```

### Running it by hand (CloudShell)

```bash
cd infra
terraform init
terraform plan -out=tfplan
terraform apply tfplan
terraform output -raw tickets_url
```

### Running the tests

```bash
python -m unittest discover -s tests -v
```

## Problems I hit and how I fixed them

| Problem | Fix |
|---|---|
| Bedrock returned 429 "Too many tokens per day" (quota was 0 on a new account) | Switched to OpenAI with a provider setting, raised a quota request |
| OpenAI returned 401 because the secret's key name didn't match and a warm Lambda cached the bad value | Made the secret reader accept several formats, then redeployed |
| CloudShell ran out of space during `terraform init` | Moved Terraform's working data to `/tmp` with `TF_DATA_DIR` |
| GitHub Actions couldn't assume the AWS role ("Not authorized to perform sts:AssumeRoleWithWebIdentity") | Printed the real OIDC token claims and found GitHub sends the `sub` with IDs (`owner@id/repo@id`), then matched the trust policy to it exactly |
| The API URL appeared in public pipeline logs | Marked the output sensitive and deleted the old logs |
| Pipeline warned that actions ran on the old Node.js 20 | Moved each action to the version built for Node 24, checking release notes; two needed a second bump |
| Turning on access logs failed: not authorized to perform `logs:CreateLogDelivery` | Added the log delivery permissions AWS documents for HTTP API logging, then re-ran the whole pipeline because the saved plan was stale |
| The IAM policy editor kept reporting a JSON syntax error | Old text wasn't fully cleared, so two policies were mixed together. Cleared the editor completely (character counter back to 10240) before pasting |

## Project status

- [x] Phase 1: Secure AWS setup (MFA, budget alert, role-based access)
- [x] Phase 2: Basic version (API saves a ticket, no AI yet)
- [x] Phase 3: AI triage (OpenAI via Secrets Manager, Bedrock pending quota approval)
- [x] Phase 4: Rebuild everything in Terraform (remote state in S3)
- [x] Phase 5: GitHub Actions pipeline with OIDC, approval gate and Checkov
- [x] Phase 6: Hardening (API key authorizer, access logs, X-Ray tracing, blocking Checkov scan, permissions boundary, Node 24 actions)

## What I'd add next

- Customer-managed KMS keys for the table and logs, for a client holding personal data
- Automatic key rotation and per-client keys (or Amazon Cognito / JWT auth for named users)
- AWS WAF in front of the API to block known bad traffic
- Switch the AI provider to Amazon Bedrock once the quota is approved
- A separate `prod` environment deployed from the same Terraform

## Repo structure

```
src/                 Lambda code: lambda_function.py (triage), authorizer.py (API key check)
infra/               Terraform (versions, variables, main, outputs)
tests/               Unit tests with fake AWS and fake AI
docs/                Architecture diagram
.github/workflows/   CI/CD pipeline (deploy.yml)
```

## Author

Nnanyere Uzoma
[LinkedIn](https://www.linkedin.com/in/nnanyereuzoma) · [Portfolio](https://nnanyere.netlify.app/)


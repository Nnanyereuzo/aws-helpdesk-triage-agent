IT Help Desk Triage Agent on AWS

An AI agent that triages IT help desk tickets. Someone reports an IT problem, the agent works out what kind of issue it is and how urgent it is, suggests first fix steps, and saves it as a ticket.

I'm building this to practise agentic AI, cloud security and DevOps alongside my Digital Witch Cohort 7 training. I'm doing the AWS setup by hand first so I understand each piece, then rebuilding it all in Terraform with a GitHub Actions pipeline.

Architecture diagram

Solid = built. Dashed = planned.

How it works
An IT user sends an issue to API Gateway (POST /tickets).
API Gateway invokes a Lambda function written in Python.
Lambda sends the issue to Amazon Bedrock, which returns a category, an urgency rating and suggested fix steps.
Lambda saves the ticket to DynamoDB.

If the AI call fails, the ticket is still saved as "unclassified", so no ticket is lost.

Tech stack
Area	Tools
Compute	AWS Lambda (Python)
API	Amazon API Gateway
AI	Amazon Bedrock
Database	Amazon DynamoDB
Security	IAM (least privilege), Secrets Manager, CloudTrail
Monitoring	CloudWatch
Infrastructure as code	Terraform
CI/CD	GitHub Actions, Checkov security scanning
| Region | eu-north-1 (Stockholm) |
Security decisions
MFA on the root user, and day-to-day access through a role with temporary credentials, not the root account.
No long-lived access keys. I use CloudShell for the command line, and GitHub Actions will use OIDC to get short-lived credentials.
Least privilege. The Lambda role can only add and read items in one table, in one region. It can't delete, scan the table or touch anything else.
Secrets stay out of Git. Terraform state, .tfvars and .env files are in .gitignore.
Cost guardrail. A monthly budget alert catches runaway costs early.
Design choices
Serverless, no VPC. Every service here is AWS-managed and multi-AZ by default, and access is controlled with IAM. A VPC would add NAT or endpoint costs with no security gain for this design. If Lambda needed to reach a private database, I'd move it into private subnets across two AZs and use VPC endpoints.
Bedrock over an external AI API, so ticket data stays inside my AWS account and access is controlled with IAM.
DynamoDB on-demand, because each ticket is a simple record and I only pay per request.
Stockholm region (eu-north-1). I planned London for UK data residency, but the free plan locks projects to one region. Data still stays in the EU. In Terraform the region will be a variable, so moving to eu-west-2 is a one-line change.
Project status
[x] Phase 1: Secure AWS setup (MFA, budget alert, role-based access)
[x] Phase 2: Basic version (API saves a ticket, no AI yet)
[x] Phase 3: Add the AI agent (Bedrock)
[ ] Phase 4: Rebuild everything in Terraform
[ ] Phase 5: GitHub Actions pipeline with OIDC and Checkov
[ ] Phase 6: Hardening and write-up
Repo structure
src/                 Lambda function code
infra/               Terraform
tests/               Tests
docs/                Architecture diagram and notes
.github/workflows/   CI/CD pipeline
Author

Nnanyere Uzoma LinkedIn · Portfolio
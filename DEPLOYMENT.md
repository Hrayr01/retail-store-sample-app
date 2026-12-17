# Deploying the retail store to AWS (ECS Fargate)

This fork replaces the upstream Terraform and pipelines with its own:

| Path | What it is |
| --- | --- |
| `bootstrap/github-oidc.yaml` | One-time CloudFormation stack: Terraform state bucket + IAM role that GitHub Actions assumes through OIDC |
| `infra/ecr/` | Terraform: one ECR repository per service |
| `infra/app/` | Terraform: VPC, ALB, ECS Fargate cluster and services, RDS, DynamoDB, ElastiCache, SQS, IAM |
| `.github/workflows/deploy.yml` | On push to `main`: create ECR → build & push 5 images → `terraform apply` |
| `.github/workflows/ci.yml` | On PRs/branches: `terraform fmt/validate` + Docker builds (no AWS access) |
| `.github/workflows/destroy.yml` | Manual: delete everything to stop spending credits |

## Architecture

```
Internet ──► ALB :80 ──► ui ──(ECS Service Connect)──► catalog ──► RDS MySQL
                          │                         ├► carts   ──► DynamoDB
                          │                         ├► orders  ──► RDS PostgreSQL, SQS
                          │                         └► checkout ──► ElastiCache Redis ; ──► orders
```

* **Orchestration:** Amazon ECS on Fargate, 1 task per service. Services find each other
  with ECS Service Connect (`http://catalog`, `http://carts`, ...).
* **Images:** built in GitHub Actions from each service's own `src/<service>/Dockerfile`,
  tagged with the git commit SHA, pushed to ECR (scan on push enabled).
* **Networking:** RDS and Redis sit in private subnets with no internet route. Tasks run in
  public subnets without a NAT gateway (saves ~$35/month) but their security group only
  accepts traffic from the ALB and from each other.
* **Secrets:** RDS generates and stores DB passwords in Secrets Manager
  (`manage_master_user_password`). ECS injects them into the containers; they never appear
  in code or in GitHub.

## IAM / least privilege

* GitHub → AWS uses **OIDC**: no AWS access keys are stored in GitHub. The deploy role can
  only be assumed by workflows running on `main` of this repository.
* The deploy role may only use the services this project needs, only in the deploy region,
  and may only create IAM roles named `retail-*` and pass them only to ECS tasks.
* Every microservice has **its own** execution role (pull image, write logs, read *its own*
  DB secret) and task role (application permissions):
  * `carts` → item-level DynamoDB actions on its table only
  * `orders` → `sqs:SendMessage` to its queue only
  * `ui`, `catalog`, `checkout` → no AWS API access at all

## Screenshots

**Deploy pipeline on `main`**

![Deploy pipeline, all jobs green](docs/screenshots/pipeline.png)

**Service health (`/topology`)**: every service is healthy and connected to its AWS backend

![Topology page](docs/screenshots/topology.png)

**Completed order**: passes through `ui`, `carts`, `checkout` and `orders`

![Order confirmation](docs/screenshots/order.png)

**Store**

![Home page](docs/screenshots/home.png)
![Catalog page](docs/screenshots/catalog.png)

## First-time setup

1. **AWS:** open CloudFormation → *Create stack* → upload `bootstrap/github-oidc.yaml`
   (region `eu-central-1`). When it finishes, copy the three **Outputs**.
2. **GitHub:** repository *Settings → Secrets and variables → Actions → Variables*, add:
   `AWS_ROLE_ARN`, `TF_STATE_BUCKET`, `AWS_REGION` (values from step 1).
3. Push to `main` (or run the *Deploy* workflow by hand). The first run takes ~20 minutes
   (RDS creation). The app URL is printed in the workflow summary.

To remove everything: *Actions → Destroy → Run workflow*, type `destroy`.

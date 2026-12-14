# Container registries for every service. Applied before images are built,
# so the pipeline has somewhere to push them.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # bucket / key / region are passed with -backend-config from the pipeline
  backend "s3" {}
}

variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "project" {
  type    = string
  default = "retail"
}

variable "services" {
  type    = list(string)
  default = ["ui", "catalog", "cart", "orders", "checkout"]
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
    }
  }
}

resource "aws_ecr_repository" "this" {
  for_each = toset(var.services)

  name                 = "${var.project}-${each.key}"
  image_tag_mutability = "IMMUTABLE" # every image is tagged with the git commit SHA
  force_delete         = true        # lets the destroy workflow remove repos that still hold images

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "this" {
  for_each   = aws_ecr_repository.this
  repository = each.value.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep only the last 10 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}

output "repository_urls" {
  value = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}

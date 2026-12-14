# One ECS Fargate service (one microservice) with its own IAM roles.
#   execution role -> used by ECS itself: pull image, write logs, read this service's secrets
#   task role      -> used by the application code: only the AWS APIs this service needs

variable "project" { type = string }
variable "name" { type = string }
variable "image" { type = string }
variable "region" { type = string }
variable "cluster_arn" { type = string }
variable "namespace_arn" { type = string }
variable "subnet_ids" { type = list(string) }
variable "security_group_id" { type = string }
variable "log_group_name" { type = string }

variable "cpu" {
  type    = number
  default = 256
}

variable "memory" {
  type    = number
  default = 512
}

variable "environment" {
  type    = map(string)
  default = {}
}

variable "secrets" {
  description = "Env var name -> Secrets Manager reference (arn:json-key::)"
  type        = map(string)
  default     = {}
}

variable "secret_arns" {
  description = "Secrets the execution role may read"
  type        = list(string)
  default     = []
}

variable "task_policy_json" {
  description = "IAM policy for the application itself (null = no AWS access)"
  type        = string
  default     = null
}

variable "target_group_arn" {
  type    = string
  default = null
}

locals {
  container_name = "${var.name}-service"
}

# ---------- IAM ----------

data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name               = "${var.project}-${var.name}-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_secrets" {
  count = length(var.secret_arns) > 0 ? 1 : 0

  name = "read-own-secrets"
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = var.secret_arns
    }]
  })
}

resource "aws_iam_role" "task" {
  name               = "${var.project}-${var.name}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy" "task" {
  count = var.task_policy_json == null ? 0 : 1

  name   = "app-permissions"
  role   = aws_iam_role.task.id
  policy = var.task_policy_json
}

# ---------- Task definition + service ----------

resource "aws_ecs_task_definition" "this" {
  family                   = "${var.project}-${var.name}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.cpu
  memory                   = var.memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = local.container_name
    image     = var.image
    essential = true

    portMappings = [{
      name          = local.container_name
      containerPort = 8080
      protocol      = "tcp"
    }]

    environment = [for k, v in merge({ AWS_REGION = var.region }, var.environment) : { name = k, value = v }]
    secrets     = [for k, v in var.secrets : { name = k, valueFrom = v }]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = var.log_group_name
        awslogs-region        = var.region
        awslogs-stream-prefix = var.name
      }
    }
  }])
}

resource "aws_ecs_service" "this" {
  name                              = var.name
  cluster                           = var.cluster_arn
  task_definition                   = aws_ecs_task_definition.this.arn
  desired_count                     = 1
  launch_type                       = "FARGATE"
  wait_for_steady_state             = true
  health_check_grace_period_seconds = var.target_group_arn == null ? null : 180

  network_configuration {
    subnets          = var.subnet_ids
    security_groups  = [var.security_group_id]
    assign_public_ip = true
  }

  # If a new version does not start, ECS rolls back and the pipeline turns red
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # Service Connect: other services reach this one at http://<name>
  service_connect_configuration {
    enabled   = true
    namespace = var.namespace_arn

    service {
      port_name      = local.container_name
      discovery_name = var.name

      client_alias {
        dns_name = var.name
        port     = 80
      }
    }
  }

  dynamic "load_balancer" {
    for_each = var.target_group_arn == null ? [] : [var.target_group_arn]
    content {
      target_group_arn = load_balancer.value
      container_name   = local.container_name
      container_port   = 8080
    }
  }
}

output "service_name" {
  value = aws_ecs_service.this.name
}

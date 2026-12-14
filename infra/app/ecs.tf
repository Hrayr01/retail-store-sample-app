locals {
  registry  = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.region}.amazonaws.com"
  image     = { for s in ["ui", "catalog", "cart", "orders", "checkout"] : s => "${local.registry}/${var.project}-${s}:${var.image_tag}" }
  java_opts = "-XX:MaxRAMPercentage=75.0"

  catalog_secret = aws_db_instance.catalog.master_user_secret[0].secret_arn
  orders_secret  = aws_db_instance.orders.master_user_secret[0].secret_arn

  common = {
    project           = var.project
    region            = var.region
    cluster_arn       = aws_ecs_cluster.this.arn
    namespace_arn     = aws_service_discovery_http_namespace.this.arn
    subnet_ids        = aws_subnet.public[*].id
    security_group_id = aws_security_group.services.id
    log_group_name    = aws_cloudwatch_log_group.this.name
  }
}

resource "aws_ecs_cluster" "this" {
  name = var.project
}

# Namespace used by ECS Service Connect (service-to-service discovery)
resource "aws_service_discovery_http_namespace" "this" {
  name = var.project
}

resource "aws_cloudwatch_log_group" "this" {
  name              = "/ecs/${var.project}"
  retention_in_days = 7
}

# ---------- catalog (Go) -> RDS MySQL ----------
module "catalog" {
  source = "./modules/service"
  name   = "catalog"
  image  = local.image["catalog"]

  project           = local.common.project
  region            = local.common.region
  cluster_arn       = local.common.cluster_arn
  namespace_arn     = local.common.namespace_arn
  subnet_ids        = local.common.subnet_ids
  security_group_id = local.common.security_group_id
  log_group_name    = local.common.log_group_name

  environment = {
    RETAIL_CATALOG_PERSISTENCE_PROVIDER = "mysql"
    RETAIL_CATALOG_PERSISTENCE_ENDPOINT = "${aws_db_instance.catalog.address}:${aws_db_instance.catalog.port}"
    RETAIL_CATALOG_PERSISTENCE_DB_NAME  = aws_db_instance.catalog.db_name
    RETAIL_CATALOG_SEARCH_ENABLED       = "false"
  }
  secrets = {
    RETAIL_CATALOG_PERSISTENCE_USER     = "${local.catalog_secret}:username::"
    RETAIL_CATALOG_PERSISTENCE_PASSWORD = "${local.catalog_secret}:password::"
  }
  secret_arns = [local.catalog_secret]
}

# ---------- cart (Java) -> DynamoDB ----------
module "cart" {
  source = "./modules/service"
  name   = "carts"
  image  = local.image["cart"]
  cpu    = 512
  memory = 1024

  project           = local.common.project
  region            = local.common.region
  cluster_arn       = local.common.cluster_arn
  namespace_arn     = local.common.namespace_arn
  subnet_ids        = local.common.subnet_ids
  security_group_id = local.common.security_group_id
  log_group_name    = local.common.log_group_name

  environment = {
    JAVA_OPTS                                   = local.java_opts
    RETAIL_CART_PERSISTENCE_PROVIDER            = "dynamodb"
    RETAIL_CART_PERSISTENCE_DYNAMODB_TABLE_NAME = aws_dynamodb_table.carts.name
  }

  # Only item-level access to its own table and index
  task_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem",
        "dynamodb:DeleteItem", "dynamodb:Query", "dynamodb:Scan",
        "dynamodb:BatchGetItem", "dynamodb:BatchWriteItem", "dynamodb:DescribeTable"
      ]
      Resource = [aws_dynamodb_table.carts.arn, "${aws_dynamodb_table.carts.arn}/index/*"]
    }]
  })
}

# ---------- orders (Java) -> RDS PostgreSQL + SQS ----------
module "orders" {
  source = "./modules/service"
  name   = "orders"
  image  = local.image["orders"]
  cpu    = 512
  memory = 1024

  project           = local.common.project
  region            = local.common.region
  cluster_arn       = local.common.cluster_arn
  namespace_arn     = local.common.namespace_arn
  subnet_ids        = local.common.subnet_ids
  security_group_id = local.common.security_group_id
  log_group_name    = local.common.log_group_name

  environment = {
    JAVA_OPTS                          = local.java_opts
    RETAIL_ORDERS_PERSISTENCE_PROVIDER = "postgres"
    RETAIL_ORDERS_PERSISTENCE_ENDPOINT = "${aws_db_instance.orders.address}:${aws_db_instance.orders.port}"
    RETAIL_ORDERS_PERSISTENCE_NAME     = aws_db_instance.orders.db_name
    RETAIL_ORDERS_MESSAGING_PROVIDER   = "sqs"
    RETAIL_ORDERS_MESSAGING_SQS_TOPIC  = aws_sqs_queue.orders.name
    SPRING_CLOUD_AWS_REGION_STATIC     = var.region
  }
  secrets = {
    RETAIL_ORDERS_PERSISTENCE_USERNAME = "${local.orders_secret}:username::"
    RETAIL_ORDERS_PERSISTENCE_PASSWORD = "${local.orders_secret}:password::"
  }
  secret_arns = [local.orders_secret]

  # Only send to its own queue
  task_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:SendMessage", "sqs:GetQueueUrl", "sqs:GetQueueAttributes"]
      Resource = aws_sqs_queue.orders.arn
    }]
  })
}

# ---------- checkout (Node.js) -> ElastiCache Redis ----------
module "checkout" {
  source = "./modules/service"
  name   = "checkout"
  image  = local.image["checkout"]

  project           = local.common.project
  region            = local.common.region
  cluster_arn       = local.common.cluster_arn
  namespace_arn     = local.common.namespace_arn
  subnet_ids        = local.common.subnet_ids
  security_group_id = local.common.security_group_id
  log_group_name    = local.common.log_group_name

  environment = {
    RETAIL_CHECKOUT_PERSISTENCE_PROVIDER  = "redis"
    RETAIL_CHECKOUT_PERSISTENCE_REDIS_URL = "redis://${aws_elasticache_cluster.checkout.cache_nodes[0].address}:6379"
    RETAIL_CHECKOUT_ENDPOINTS_ORDERS      = "http://${module.orders.service_name}"
  }
}

# ---------- ui (Java) -> behind the public ALB ----------
module "ui" {
  source = "./modules/service"
  name   = "ui"
  image  = local.image["ui"]
  cpu    = 512
  memory = 1024

  project           = local.common.project
  region            = local.common.region
  cluster_arn       = local.common.cluster_arn
  namespace_arn     = local.common.namespace_arn
  subnet_ids        = local.common.subnet_ids
  security_group_id = local.common.security_group_id
  log_group_name    = local.common.log_group_name

  target_group_arn = aws_lb_target_group.ui.arn

  environment = {
    JAVA_OPTS                    = local.java_opts
    RETAIL_UI_ENDPOINTS_CATALOG  = "http://${module.catalog.service_name}"
    RETAIL_UI_ENDPOINTS_CARTS    = "http://${module.cart.service_name}"
    RETAIL_UI_ENDPOINTS_ORDERS   = "http://${module.orders.service_name}"
    RETAIL_UI_ENDPOINTS_CHECKOUT = "http://${module.checkout.service_name}"
    RETAIL_UI_SEARCH_ENABLED     = "false"
  }

  depends_on = [aws_lb_listener.http]
}

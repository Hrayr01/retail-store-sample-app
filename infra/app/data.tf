# Managed AWS backends for each service:
#   catalog  -> RDS MySQL
#   orders   -> RDS PostgreSQL + SQS queue for order events
#   cart     -> DynamoDB
#   checkout -> ElastiCache (Redis)
# DB passwords are generated and stored by RDS itself in Secrets Manager
# (manage_master_user_password), so no password appears in code or in GitHub.

resource "aws_db_subnet_group" "this" {
  name       = "${var.project}-db"
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_db_instance" "catalog" {
  identifier                  = "${var.project}-catalog"
  engine                      = "mysql"
  engine_version              = "8.4"
  instance_class              = "db.t4g.micro"
  allocated_storage           = 20
  storage_type                = "gp3"
  db_name                     = "catalog"
  username                    = "catalog"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.this.name
  vpc_security_group_ids      = [aws_security_group.data.id]
  storage_encrypted           = true
  skip_final_snapshot         = true
  apply_immediately           = true
}

resource "aws_db_instance" "orders" {
  identifier                  = "${var.project}-orders"
  engine                      = "postgres"
  engine_version              = "17"
  instance_class              = "db.t4g.micro"
  allocated_storage           = 20
  storage_type                = "gp3"
  db_name                     = "orders"
  username                    = "orders"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.this.name
  vpc_security_group_ids      = [aws_security_group.data.id]
  storage_encrypted           = true
  skip_final_snapshot         = true
  apply_immediately           = true
}

resource "aws_dynamodb_table" "carts" {
  name         = "${var.project}-carts"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  attribute {
    name = "customerId"
    type = "S"
  }

  # The cart service queries carts by customer through this index
  global_secondary_index {
    name            = "idx_global_customerId"
    hash_key        = "customerId"
    projection_type = "ALL"
  }
}

resource "aws_elasticache_subnet_group" "this" {
  name       = "${var.project}-cache"
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_elasticache_cluster" "checkout" {
  cluster_id         = "${var.project}-checkout"
  engine             = "redis"
  engine_version     = "7.1"
  node_type          = "cache.t4g.micro"
  num_cache_nodes    = 1
  port               = 6379
  subnet_group_name  = aws_elasticache_subnet_group.this.name
  security_group_ids = [aws_security_group.data.id]
}

resource "aws_sqs_queue" "orders" {
  name                      = "${var.project}-orders-events"
  message_retention_seconds = 86400
  sqs_managed_sse_enabled   = true
}

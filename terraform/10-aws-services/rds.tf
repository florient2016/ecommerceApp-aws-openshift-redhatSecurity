data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  cluster_azs = distinct([for s in data.aws_subnet.private : s.availability_zone])
  need_extra  = length(local.cluster_azs) < 2
}

# RDS wants a subnet group spanning two AZs, even for a single-AZ instance.
resource "aws_subnet" "db_extra" {
  count             = local.need_extra ? 1 : 0
  vpc_id            = data.aws_vpc.cluster.id
  cidr_block        = var.extra_subnet_cidr
  availability_zone = [for az in data.aws_availability_zones.available.names : az if !contains(local.cluster_azs, az)][0]

  tags = {
    Name = "${var.app_name}-db-extra"
  }

  lifecycle {
    precondition {
      condition     = var.extra_subnet_cidr != ""
      error_message = "The cluster subnets are in one AZ only: set EXTRA_SUBNET_CIDR in config/common.env (a free /28 of the VPC)."
    }
  }
}

resource "aws_db_subnet_group" "main" {
  name       = "${var.app_name}-db"
  subnet_ids = concat(var.private_subnet_ids, aws_subnet.db_extra[*].id)
}

resource "aws_db_parameter_group" "main" {
  name   = "${var.app_name}-pg16"
  family = "postgres16"

  # Refuse any connection without TLS.
  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
}

# One small instance for the three environments (one database and one user per
# environment and service). In a real production, prod has its own Multi-AZ instance.
resource "aws_db_instance" "main" {
  identifier     = "${var.app_name}-db"
  engine         = "postgres"
  engine_version = "16"
  instance_class = var.db_instance_class

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true
  kms_key_id        = aws_kms_key.main.arn

  db_name  = "postgres"
  username = "nimba_admin"
  # RDS generates the master password, stores it in Secrets Manager (encrypted
  # with our key) and rotates it. Terraform never sees it, so it is not in the state.
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.main.key_id

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.data.id]
  parameter_group_name   = aws_db_parameter_group.main.name
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period    = 1
  auto_minor_version_upgrade = true
  deletion_protection        = false
  skip_final_snapshot        = true
  apply_immediately          = true
}

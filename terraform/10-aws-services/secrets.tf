# Application secrets, one JSON document per environment and use. Keys are
# already the environment variable names the services read, so an ExternalSecret
# only has to "extract" the document.
#
# Terraform generates these passwords, so they are in the Terraform state: the
# state bucket is encrypted, private and versioned (00-bootstrap). The RDS master
# password is not in the state (manage_master_user_password).

resource "random_password" "db" {
  for_each = local.databases
  length   = 32
  special  = false
}

resource "random_password" "hmac" {
  for_each = local.envs
  length   = 48
  special  = false
}

resource "random_password" "internal" {
  for_each = local.envs
  length   = 40
  special  = false
}

resource "aws_secretsmanager_secret" "db" {
  for_each                = local.databases
  name                    = "${var.app_name}/${each.value.env}/${each.value.service}-db"
  description             = "${each.value.service} database credentials, ${each.value.env}"
  kms_key_id              = aws_kms_key.main.arn
  recovery_window_in_days = var.secret_recovery_days
}

resource "aws_secretsmanager_secret_version" "db" {
  for_each  = local.databases
  secret_id = aws_secretsmanager_secret.db[each.key].id
  secret_string = jsonencode({
    DB_HOST     = aws_db_instance.main.address
    DB_PORT     = tostring(aws_db_instance.main.port)
    DB_NAME     = "${each.value.service}_${each.value.env}"
    DB_USER     = "${each.value.service}_${each.value.env}"
    DB_PASSWORD = random_password.db[each.key].result
    DB_SSLMODE  = "require"
  })
  # The rotation script (35-rotate-db-password.sh) writes new versions: do not undo them.
  lifecycle {
    ignore_changes = [secret_string]
  }
}

resource "aws_secretsmanager_secret" "redis" {
  for_each                = local.envs
  name                    = "${var.app_name}/${each.key}/redis"
  description             = "Redis endpoint and AUTH token, ${each.key}"
  kms_key_id              = aws_kms_key.main.arn
  recovery_window_in_days = var.secret_recovery_days
}

resource "aws_secretsmanager_secret_version" "redis" {
  for_each  = local.envs
  secret_id = aws_secretsmanager_secret.redis[each.key].id
  secret_string = jsonencode({
    REDIS_HOST     = aws_elasticache_replication_group.main.primary_endpoint_address
    REDIS_PORT     = "6379"
    REDIS_PASSWORD = random_password.redis_auth.result
    REDIS_TLS      = "true"
  })
}

resource "aws_secretsmanager_secret" "payment" {
  for_each                = local.envs
  name                    = "${var.app_name}/${each.key}/payment"
  description             = "Card fingerprint key and orders<->payment token, ${each.key}"
  kms_key_id              = aws_kms_key.main.arn
  recovery_window_in_days = var.secret_recovery_days
}

resource "aws_secretsmanager_secret_version" "payment" {
  for_each  = local.envs
  secret_id = aws_secretsmanager_secret.payment[each.key].id
  secret_string = jsonencode({
    PAYMENT_HMAC_KEY = random_password.hmac[each.key].result
    INTERNAL_TOKEN   = random_password.internal[each.key].result
  })
}

# CI/CD secrets: created empty here, their values are written by the scripts
# (40-cicd.sh: GitHub token and cosign key pair, 50-acs.sh: ACS API token), so
# that a private key is never in the Terraform state.
resource "aws_secretsmanager_secret" "cicd" {
  for_each                = toset(["github", "cosign", "acs"])
  name                    = "${var.app_name}/cicd/${each.key}"
  description             = "CI/CD: ${each.key}"
  kms_key_id              = aws_kms_key.main.arn
  recovery_window_in_days = var.secret_recovery_days
}

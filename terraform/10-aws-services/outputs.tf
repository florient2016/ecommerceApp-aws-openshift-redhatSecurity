output "account_id" {
  value = local.account_id
}

output "ecr_registry" {
  description = "Registry host of the account, prefix of every image."
  value       = "${local.account_id}.dkr.ecr.${var.aws_region}.amazonaws.com"
}

output "ecr_repositories" {
  value = { for k, r in aws_ecr_repository.app : k => r.repository_url }
}

output "rds_address" {
  value = aws_db_instance.main.address
}

output "rds_master_secret_arn" {
  description = "Secret created and rotated by RDS for the master user (used once, by the database bootstrap job)."
  value       = aws_db_instance.main.master_user_secret[0].secret_arn
}

output "redis_address" {
  value = aws_elasticache_replication_group.main.primary_endpoint_address
}

output "queue_urls" {
  value = { for e, q in aws_sqs_queue.orders : e => q.url }
}

output "vpc_cidr" {
  description = "Used by the NetworkPolicies to allow egress to RDS and Redis."
  value       = data.aws_vpc.cluster.cidr_block
}

output "role_arns" {
  value = { for k, r in aws_iam_role.sa : k => r.arn }
}

output "kms_key_arn" {
  value = aws_kms_key.main.arn
}

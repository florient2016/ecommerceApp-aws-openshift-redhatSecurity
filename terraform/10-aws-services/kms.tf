# One customer managed key encrypts everything sensitive of the project:
# Secrets Manager secrets, RDS storage, Redis at rest, SQS messages, ECR images.
# Who may decrypt is decided by IAM (the roles below), and every use is in CloudTrail.
resource "aws_kms_key" "main" {
  description             = "${var.app_name}: secrets, RDS, Redis, SQS and ECR of the e-commerce platform"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

resource "aws_kms_alias" "main" {
  name          = "alias/${var.app_name}-ecommerce"
  target_key_id = aws_kms_key.main.key_id
}

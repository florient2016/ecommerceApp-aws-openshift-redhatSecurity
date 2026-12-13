# Immutable tags: once "catalog:abc123" is pushed it can never be replaced by
# another image. Deployments use the digest anyway (module 4).
resource "aws_ecr_repository" "app" {
  for_each             = toset(var.services)
  name                 = "${var.app_name}/${each.key}"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.main.arn
  }
}

# Keep the 20 most recent images per repository. Signatures and attestations
# (tags sha256-...sig / .att) count as images too.
resource "aws_ecr_lifecycle_policy" "app" {
  for_each   = aws_ecr_repository.app
  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "keep the last 20 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 20 }
      action       = { type = "expire" }
    }]
  })
}

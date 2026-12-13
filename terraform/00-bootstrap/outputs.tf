output "state_bucket" {
  description = "S3 bucket holding the Terraform state of the other stacks."
  value       = aws_s3_bucket.tfstate.bucket
}

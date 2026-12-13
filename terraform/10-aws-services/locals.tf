data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

data "aws_subnet" "private" {
  for_each = toset(var.private_subnet_ids)
  id       = each.value
}

data "aws_vpc" "cluster" {
  id = one(distinct([for s in data.aws_subnet.private : s.vpc_id]))
}

data "aws_iam_openid_connect_provider" "cluster" {
  url = "https://${var.oidc_endpoint}"
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  envs       = toset(var.environments)
  oidc_arn   = data.aws_iam_openid_connect_provider.cluster.arn

  # Kubernetes service accounts allowed to assume each role (IRSA / STS web identity).
  # A role trusts exact "system:serviceaccount:<namespace>:<name>" subjects, nothing broader.
  ecr_pull_subjects = concat(
    [for e in var.environments : "system:serviceaccount:${var.app_name}-${e}:ecr-token"],
    ["system:serviceaccount:kyverno:ecr-token"],
  )

  # Per environment, per service database: catalog_dev, orders_prod...
  databases = {
    for pair in setproduct(var.environments, ["catalog", "orders"]) :
    "${pair[0]}-${pair[1]}" => { env = pair[0], service = pair[1] }
  }
}

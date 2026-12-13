# IAM roles for Kubernetes service accounts (STS web identity, often called IRSA).
# The pod receives a short-lived token signed by the cluster OIDC issuer; AWS STS
# exchanges it for temporary credentials of the role, if the "sub" of the token is
# exactly the service account trusted below. No access key exists anywhere.

locals {
  roles = merge(
    { for e in var.environments : "${e}-eso" => {
      subjects    = ["system:serviceaccount:${var.app_name}-${e}:eso-reader"]
      description = "External Secrets Operator: read ${var.app_name}/${e}/* in Secrets Manager"
    } },
    { for e in var.environments : "${e}-orders" => {
      subjects    = ["system:serviceaccount:${var.app_name}-${e}:orders"]
      description = "orders service: send to the ${e} orders queue"
    } },
    { for e in var.environments : "${e}-payment" => {
      subjects    = ["system:serviceaccount:${var.app_name}-${e}:payment"]
      description = "payment worker: consume the ${e} orders queue"
    } },
    {
      "ecr-pull" = {
        subjects    = local.ecr_pull_subjects
        description = "ECR read-only token for pulling ${var.app_name}/* images (apps, Kyverno)"
      }
      "cicd-ecr-push" = {
        subjects    = ["system:serviceaccount:${var.app_name}-cicd:ecr-token"]
        description = "Tekton: push images, signatures and attestations to ${var.app_name}/*"
      }
      "cicd-eso" = {
        subjects = [
          "system:serviceaccount:${var.app_name}-cicd:eso-reader",
          "system:serviceaccount:openshift-pipelines:eso-reader",
        ]
        description = "External Secrets Operator: read ${var.app_name}/cicd/* (GitHub token, cosign key, ACS token)"
      }
    },
  )
}

data "aws_iam_policy_document" "trust" {
  for_each = local.roles
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_endpoint}:sub"
      values   = each.value.subjects
    }
  }
}

resource "aws_iam_role" "sa" {
  for_each             = local.roles
  name                 = "${var.app_name}-${each.key}"
  description          = each.value.description
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = 3600
}

# ---------------------------------------------------------------- permissions

data "aws_iam_policy_document" "eso" {
  for_each = local.envs
  statement {
    sid       = "ReadOwnEnvironmentSecrets"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = ["arn:${local.partition}:secretsmanager:${var.aws_region}:${local.account_id}:secret:${var.app_name}/${each.key}/*"]
  }
  statement {
    sid       = "DecryptWithProjectKey"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.main.arn]
  }
}

data "aws_iam_policy_document" "orders" {
  for_each = local.envs
  statement {
    actions   = ["sqs:SendMessage", "sqs:GetQueueUrl", "sqs:GetQueueAttributes"]
    resources = [aws_sqs_queue.orders[each.key].arn]
  }
  statement {
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [aws_kms_key.main.arn]
  }
}

data "aws_iam_policy_document" "payment" {
  for_each = local.envs
  statement {
    actions = [
      "sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility",
      "sqs:GetQueueUrl", "sqs:GetQueueAttributes",
    ]
    resources = [aws_sqs_queue.orders[each.key].arn]
  }
  statement {
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.main.arn]
  }
}

data "aws_iam_policy_document" "ecr_pull" {
  statement {
    sid       = "Login"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "PullProjectImages"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability", "ecr:DescribeImages"]
    resources = [for r in aws_ecr_repository.app : r.arn]
  }
  statement {
    sid       = "DecryptLayers"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.main.arn]
  }
}

data "aws_iam_policy_document" "ecr_push" {
  source_policy_documents = [data.aws_iam_policy_document.ecr_pull.json]
  statement {
    sid = "PushProjectImages"
    actions = [
      "ecr:PutImage", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload",
    ]
    resources = [for r in aws_ecr_repository.app : r.arn]
  }
  statement {
    sid       = "EncryptLayers"
    actions   = ["kms:GenerateDataKey"]
    resources = [aws_kms_key.main.arn]
  }
}

data "aws_iam_policy_document" "cicd_eso" {
  statement {
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = ["arn:${local.partition}:secretsmanager:${var.aws_region}:${local.account_id}:secret:${var.app_name}/cicd/*"]
  }
  statement {
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.main.arn]
  }
}

locals {
  role_policies = merge(
    { for e in var.environments : "${e}-eso" => data.aws_iam_policy_document.eso[e].json },
    { for e in var.environments : "${e}-orders" => data.aws_iam_policy_document.orders[e].json },
    { for e in var.environments : "${e}-payment" => data.aws_iam_policy_document.payment[e].json },
    {
      "ecr-pull"      = data.aws_iam_policy_document.ecr_pull.json
      "cicd-ecr-push" = data.aws_iam_policy_document.ecr_push.json
      "cicd-eso"      = data.aws_iam_policy_document.cicd_eso.json
    },
  )
}

resource "aws_iam_role_policy" "sa" {
  for_each = local.roles
  name     = "least-privilege"
  role     = aws_iam_role.sa[each.key].id
  policy   = local.role_policies[each.key]
}

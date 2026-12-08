# GitHub Actions -> AWS without long-lived keys.
#
# Three independent roles, each trusted by exactly one GitHub OIDC subject. No role can
# assume another (no role chaining).
#
#   role               trusted subject (sub claim)                       can do
#   ecr-push           <prefix>:ref:refs/heads/main            push to the one ECR repo
#   deploy-staging     <prefix>:environment:staging            SSM RunShellScript on staging-tagged instances
#   deploy-production  <prefix>:environment:production         SSM RunShellScript on production-tagged instances
#
# <prefix> is repo:<owner>/<repo>, or repo:<owner>@<owner id>/<repo>@<repo id> when the
# repository uses GitHub's immutable subject (set github_owner_id and github_repository_id).
#
# A job that declares `environment: staging` gets the environment subject instead of the
# branch subject, so the build job (no environment) and the deploy jobs cannot use each
# other's roles. The environment names must match the GitHub Environments exactly.

locals {
  github_oidc_url = "token.actions.githubusercontent.com"
  # Built from known values (not read from the resource) so every trust and permission
  # policy is fully visible in `terraform plan`. The roles depend on the provider below.
  github_oidc_arn = "arn:${local.partition}:iam::${local.account_id}:oidc-provider/${local.github_oidc_url}"
  ecr_repo_arn    = "arn:${local.partition}:ecr:${var.aws_region}:${local.account_id}:repository/${var.project_name}"
  deploy_envs     = toset(["staging", "production"])
  # GitHub's immutable subject adds numeric IDs: repo:owner@123/name@456:...
  # A deleted and re-created repository with the same name gets new IDs, so it cannot
  # reuse these roles. Repositories without it use repo:owner/name:...
  github_subject_prefix = var.github_repository_id == null ? "repo:${var.github_repository}" : format(
    "repo:%s@%d/%s@%d",
    split("/", var.github_repository)[0], var.github_owner_id,
    split("/", var.github_repository)[1], var.github_repository_id,
  )
  ecr_push_subject = "${local.github_subject_prefix}:ref:refs/heads/main"
}

resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 1 : 0

  url            = "https://${local.github_oidc_url}"
  client_id_list = ["sts.amazonaws.com"]
  # No thumbprint: AWS validates GitHub's certificate with its own trusted CA library.
}

# When the account already has the provider (create_github_oidc_provider = false), this
# lookup fails the plan early if it is missing, instead of failing later at assume time.
data "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 0 : 1
  arn   = local.github_oidc_arn
}

# ---------------------------------------------------------------------------
# Trust policies
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "trust_ecr_push" {
  statement {
    sid     = "GitHubMainBranchOnly"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_url}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_url}:sub"
      values   = [local.ecr_push_subject]
    }
  }
}

data "aws_iam_policy_document" "trust_deploy" {
  for_each = local.deploy_envs

  statement {
    sid     = "GitHubEnvironment${title(each.key)}Only"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_url}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_url}:sub"
      values   = ["${local.github_subject_prefix}:environment:${each.key}"]
    }
  }
}

# ---------------------------------------------------------------------------
# ecr-push role: push and inspect images in the one repository
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "ecr_push" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this action does not support resource-level permissions
  }

  statement {
    sid = "PushAndInspectThisRepository"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      # used by the immutable-tag rerun checks before building
      "ecr:DescribeImages",
      "ecr:ListImages",
    ]
    resources = [local.ecr_repo_arn]
  }
}

resource "aws_iam_role" "ecr_push" {
  name                 = "${var.project_name}-ecr-push"
  description          = "GitHub Actions (main branch) pushes images to ${var.project_name}"
  assume_role_policy   = data.aws_iam_policy_document.trust_ecr_push.json
  max_session_duration = 3600

  depends_on = [aws_iam_openid_connect_provider.github]
}

resource "aws_iam_role_policy" "ecr_push" {
  name   = "ecr-push"
  role   = aws_iam_role.ecr_push.id
  policy = data.aws_iam_policy_document.ecr_push.json
}

# ---------------------------------------------------------------------------
# deploy-<env> roles: run AWS-RunShellScript only on instances of that environment
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "deploy" {
  for_each = local.deploy_envs

  # ssm:SendCommand is authorised against BOTH the document and each target instance.
  statement {
    sid       = "RunShellScriptDocumentOnly"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:${local.partition}:ssm:${var.aws_region}::document/AWS-RunShellScript"]
  }

  statement {
    sid       = "OnlyInstancesTaggedForThisEnvironment"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:${local.partition}:ec2:${var.aws_region}:${local.account_id}:instance/*"]

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Project"
      values   = [var.project_name]
    }

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Environment"
      values   = [each.key]
    }
  }

  # Reading command results and agent status. These actions cannot be scoped to a
  # resource (documented limitation); they are read-only.
  statement {
    sid = "ReadCommandResults"
    actions = [
      "ssm:GetCommandInvocation",
      "ssm:ListCommandInvocations",
      "ssm:ListCommands",
      "ssm:DescribeInstanceInformation",
    ]
    resources = ["*"]
  }

  # Changing tags would let the role move an instance into its own environment and bypass
  # the condition above. No statement allows it; this explicit deny also overrides any
  # policy attached later by mistake.
  statement {
    sid    = "NeverModifyTags"
    effect = "Deny"
    actions = [
      "ec2:CreateTags",
      "ec2:DeleteTags",
      "ssm:AddTagsToResource",
      "ssm:RemoveTagsFromResource",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role" "deploy" {
  for_each = local.deploy_envs

  name                 = "${var.project_name}-deploy-${each.key}"
  description          = "GitHub Actions (environment ${each.key}) deploys via SSM to ${each.key} instances"
  assume_role_policy   = data.aws_iam_policy_document.trust_deploy[each.key].json
  max_session_duration = 3600

  depends_on = [aws_iam_openid_connect_provider.github]
}

resource "aws_iam_role_policy" "deploy" {
  for_each = local.deploy_envs

  name   = "deploy-${each.key}"
  role   = aws_iam_role.deploy[each.key].id
  policy = data.aws_iam_policy_document.deploy[each.key].json
}

# Instance role: what the EC2 instance itself may do. No access keys anywhere; the
# instance gets short-lived credentials from the metadata service.

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name               = "${local.name}-instance"
  description        = "EC2 ${var.environment}: pull the app image, write container logs, SSM agent"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

data "aws_iam_policy_document" "instance" {
  # Login token for any ECR registry. AWS does not support a resource here.
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  # Pull only, only this repository.
  statement {
    sid = "EcrPullAppRepository"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [data.aws_ecr_repository.app.arn]
  }

  # Write only, only this environment's log group (the group itself is made by Terraform,
  # so CreateLogGroup is not needed). CreateLogStream is authorised against the group ARN,
  # PutLogEvents against the stream ARN, so both forms are listed.
  statement {
    sid = "WriteContainerLogs"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    resources = [
      local.log_group_arn,
      "${local.log_group_arn}:log-stream:*",
    ]
  }
}

resource "aws_iam_role_policy" "instance" {
  name   = "app-runtime"
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.instance.json
}

# Lets the SSM agent register the instance and receive Run Command, which is how CI deploys
# (no SSH). This AWS managed policy is the documented minimum for the agent; it is the one
# managed policy used here (see README section 12).
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "instance" {
  name = "${local.name}-instance"
  role = aws_iam_role.instance.name
}

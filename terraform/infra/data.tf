data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# Default VPC: allowed by the task and costs nothing extra (no NAT gateway needed because
# its subnets are public).
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }

  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# Latest Amazon Linux 2023 AMI from AWS's public SSM parameter. It is used when the instance
# is created; later AMI releases do not replace a running instance (ignore_changes in ec2.tf).
data "aws_ssm_parameter" "al2023_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# Created by terraform/bootstrap; looked up, not managed here.
data "aws_ecr_repository" "app" {
  name = var.ecr_repository_name
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  name       = "${var.project_name}-${var.environment}"

  # Sorted so the choice is stable between runs.
  subnet_id = sort(data.aws_subnets.default.ids)[0]

  ecr_registry = split("/", data.aws_ecr_repository.app.repository_url)[0]
}

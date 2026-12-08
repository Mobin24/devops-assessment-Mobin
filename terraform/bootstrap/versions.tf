# Bootstrap stack: resources that must exist before anything else (remote state bucket,
# container registry, GitHub OIDC trust and CI roles).
#
# State for THIS stack is local on purpose (chicken-and-egg: it creates the bucket the
# other stack uses). terraform.tfstate is gitignored; back it up outside the repo.

terraform {
  # 1.10+ is required by the infra stack for S3 native state locking (use_lockfile).
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = var.project_name
      Stack     = "bootstrap"
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
}

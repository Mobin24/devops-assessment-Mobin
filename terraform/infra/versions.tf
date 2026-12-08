# Infra stack: the deployment target for one environment (staging or production).
# The same code serves both; the environment is chosen with a backend file and a tfvars
# file (see README section 13):
#
#   terraform init -reconfigure -backend-config=envs/staging.backend.hcl
#   terraform plan -var-file=envs/staging.tfvars

terraform {
  # 1.10+ for S3 native state locking (use_lockfile), no DynamoDB table needed.
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

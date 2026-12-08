provider "aws" {
  region = var.aws_region

  # Every resource gets these tags. The deploy roles from terraform/bootstrap only allow
  # SSM commands on instances whose Project and Environment tags match exactly.
  default_tags {
    tags = {
      Project     = var.project_name
      Environment = var.environment
      Stack       = "infra"
      ManagedBy   = "terraform"
    }
  }
}

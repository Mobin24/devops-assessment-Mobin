# terraform init -reconfigure -backend-config=envs/production.backend.hcl
bucket       = "devops-assessment-mobin-tfstate-apse1"
key          = "infra/production/terraform.tfstate"
region       = "ap-southeast-1"
encrypt      = true
use_lockfile = true # S3 native locking: a .tflock object next to the state file

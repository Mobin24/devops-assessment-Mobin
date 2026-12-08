# terraform plan -var-file=envs/staging.tfvars
environment        = "staging"
instance_type      = "t3.micro"
log_retention_days = 7

# Staging is open to the internet on port 80 only (HTTP, see README section 12).
allowed_ingress_cidrs = ["0.0.0.0/0"]

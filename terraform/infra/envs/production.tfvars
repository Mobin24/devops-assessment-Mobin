# terraform plan -var-file=envs/production.tfvars
environment        = "production"
instance_type      = "t3.micro"
log_retention_days = 30

# Example of a restricted range (203.0.113.0/24 is the RFC 5737 documentation block).
# Replace it with your office or load balancer range before applying.
allowed_ingress_cidrs = ["203.0.113.0/24"]

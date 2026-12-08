# Settings come from envs/<environment>.backend.hcl, so each environment has its own state
# file (and its own lock) in the bucket created by terraform/bootstrap.
terraform {
  backend "s3" {}
}

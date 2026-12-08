variable "aws_region" {
  description = "AWS region for every resource in this project."
  type        = string
  default     = "ap-southeast-1"
}

variable "project_name" {
  description = "Project name. Used in resource names and as the Project tag that deploy roles match on."
  type        = string
  default     = "devops-assessment"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.project_name))
    error_message = "project_name must be 3-31 characters: lowercase letters, digits and hyphens."
  }
}

variable "github_repository" {
  description = "GitHub repository allowed to assume the CI roles, as owner/repo (case-sensitive, as GitHub reports it)."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must look like owner/repo."
  }
}

variable "github_owner_id" {
  description = "Numeric ID of the repository owner. Set it (with github_repository_id) when the repository uses GitHub's immutable OIDC subject. Find it with: gh api repos/OWNER/REPO --jq .owner.id"
  type        = number
  default     = null
}

variable "github_repository_id" {
  description = "Numeric ID of the repository, for the immutable OIDC subject. Find it with: gh api repos/OWNER/REPO --jq .id"
  type        = number
  default     = null

  validation {
    condition     = (var.github_repository_id == null) == (var.github_owner_id == null)
    error_message = "Set both github_owner_id and github_repository_id, or neither."
  }
}

variable "state_bucket_name" {
  description = "Globally unique name of the S3 bucket that stores the infra stack's Terraform state."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.state_bucket_name))
    error_message = "state_bucket_name must be a valid S3 bucket name."
  }
}

variable "ecr_keep_sha_images" {
  description = "How many sha-* images the ECR lifecycle policy keeps."
  type        = number
  default     = 10
}

variable "create_github_oidc_provider" {
  description = "Create the GitHub OIDC provider. Set to false if the account already has one for token.actions.githubusercontent.com (only one is allowed per URL)."
  type        = bool
  default     = true
}

# Safety switches. Both stay false; set them to true with an apply right before the final
# destroy (cleanup step 9.9), otherwise destroy refuses to remove a non-empty bucket/repo.
variable "state_bucket_force_destroy" {
  description = "Allow destroying the state bucket even if it contains objects."
  type        = bool
  default     = false
}

variable "ecr_force_delete" {
  description = "Allow deleting the ECR repository even if it contains images."
  type        = bool
  default     = false
}

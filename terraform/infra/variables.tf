variable "environment" {
  description = "Environment name. Must match the GitHub Environment and the deploy role trust (case-sensitive)."
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be exactly \"staging\" or \"production\"."
  }
}

variable "aws_region" {
  description = "AWS region. Same as the bootstrap stack."
  type        = string
  default     = "ap-southeast-1"
}

variable "project_name" {
  description = "Project name. Used in resource names and as the Project tag that the deploy roles match on."
  type        = string
  default     = "devops-assessment"
}

variable "instance_type" {
  description = "EC2 instance type. t3.micro is Free Tier eligible."
  type        = string
  default     = "t3.micro"
}

variable "root_volume_size_gb" {
  description = "Root EBS volume size in GiB (gp3, encrypted)."
  type        = number
  default     = 10
}

variable "log_retention_days" {
  description = "How long CloudWatch keeps the container logs."
  type        = number

  validation {
    # The values CloudWatch Logs accepts.
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a value CloudWatch Logs accepts (1, 3, 5, 7, 14, 30, 60, 90, ...)."
  }
}

variable "allowed_ingress_cidrs" {
  description = "IPv4 CIDR blocks allowed to reach the app on host_port. Nothing else is open."
  type        = list(string)

  validation {
    condition     = length(var.allowed_ingress_cidrs) > 0 && alltrue([for c in var.allowed_ingress_cidrs : can(cidrnetmask(c))])
    error_message = "allowed_ingress_cidrs must be a non-empty list of IPv4 CIDR blocks."
  }
}

variable "host_port" {
  description = "Port opened on the instance (security group and docker -p)."
  type        = number
  default     = 80
}

variable "container_port" {
  description = "Port the app listens on inside the container."
  type        = number
  default     = 8080
}

variable "container_name" {
  description = "Docker container name. user_data and scripts/deploy.sh both read it from /opt/app/app.env, so they never drift."
  type        = string
  default     = "app"
}

variable "ecr_repository_name" {
  description = "ECR repository created by the bootstrap stack."
  type        = string
  default     = "devops-assessment"
}

variable "initial_image_tag" {
  description = "Image tag to start on first boot. Empty: the instance only gets ready, and the first CD run deploys the app."
  type        = string
  default     = ""
}

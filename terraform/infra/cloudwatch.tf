# Container logs (stdout/stderr of every container on the instance) arrive here through
# Docker's awslogs log driver, configured in user_data.
resource "aws_cloudwatch_log_group" "app" {
  name              = local.log_group_name
  retention_in_days = var.log_retention_days
}

locals {
  log_group_name = "/${var.project_name}/${var.environment}"
  # Built from known values (not the resource attribute) so the instance policy is fully
  # shown in the plan instead of "known after apply".
  log_group_arn = "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:${local.log_group_name}"
}

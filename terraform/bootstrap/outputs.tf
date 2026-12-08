# These values feed terraform/infra/envs/*.backend.hcl and the GitHub variables.
# Role ARNs and the bucket name are identifiers, not secrets.

output "aws_region" {
  value = var.aws_region
}

output "state_bucket_name" {
  value = aws_s3_bucket.state.bucket
}

output "ecr_repository_name" {
  value = aws_ecr_repository.app.name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "github_oidc_provider_arn" {
  value = local.github_oidc_arn
}

output "ecr_push_role_arn" {
  value = aws_iam_role.ecr_push.arn
}

output "deploy_role_arns" {
  description = "Deploy role ARN per GitHub Environment."
  value       = { for env, role in aws_iam_role.deploy : env => role.arn }
}

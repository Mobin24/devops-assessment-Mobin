output "environment" {
  value = var.environment
}

output "instance_id" {
  description = "Target for SSM commands (deploy, rollback) and Session Manager."
  value       = aws_instance.app.id
}

output "public_ip" {
  value = aws_instance.app.public_ip
}

output "app_url" {
  value = "http://${aws_instance.app.public_dns}${var.host_port == 80 ? "" : ":${var.host_port}"}"
}

output "log_group_name" {
  value = aws_cloudwatch_log_group.app.name
}

output "security_group_id" {
  value = aws_security_group.app.id
}

output "instance_role_name" {
  value = aws_iam_role.instance.name
}

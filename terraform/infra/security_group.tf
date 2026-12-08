# Inbound: only the app port from allowed_ingress_cidrs. No SSH (port 22): shell access and
# deployments go through SSM, which needs no inbound port.
#
# Outbound: only HTTPS. Everything the instance talks to uses 443: ECR and its S3 layer
# storage, SSM, CloudWatch Logs and the Amazon Linux package repositories. DNS (VPC
# resolver), the instance metadata service and Amazon Time Sync are link-local and are not
# filtered by security groups.

resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "${local.name}: app port in, HTTPS out"
  vpc_id      = data.aws_vpc.default.id

  tags = {
    Name = "${local.name}-app"
  }
}

resource "aws_vpc_security_group_ingress_rule" "app" {
  for_each = toset(var.allowed_ingress_cidrs)

  security_group_id = aws_security_group.app.id
  description       = "App over HTTP"
  ip_protocol       = "tcp"
  from_port         = var.host_port
  to_port           = var.host_port
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS to AWS APIs, ECR and package repositories"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

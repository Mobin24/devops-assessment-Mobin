resource "aws_instance" "app" {
  # nonsensitive: the AMI ID from AWS's public parameter is not a secret, and showing it
  # keeps the plan readable.
  ami                         = nonsensitive(data.aws_ssm_parameter.al2023_ami.value)
  instance_type               = var.instance_type
  subnet_id                   = local.subnet_id
  vpc_security_group_ids      = [aws_security_group.app.id]
  iam_instance_profile        = aws_iam_instance_profile.instance.name
  associate_public_ip_address = true # default VPC public IP; no Elastic IP (cost)

  # No key_name: there is no SSH key and no port 22. Shell access is SSM Session Manager.

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only: blocks SSRF-style credential theft via IMDSv1
    # 1 hop: processes on the host (dockerd, the SSM agent) reach the metadata service,
    # containers behind Docker's bridge do not, so the app cannot read the role credentials.
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  # t3 defaults to "unlimited", which bills extra CPU credits under sustained load.
  # "standard" throttles instead, so a stuck process cannot create a surprise bill.
  credit_specification {
    cpu_credits = "standard"
  }

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    environment        = var.environment
    aws_region         = var.aws_region
    log_group_name     = aws_cloudwatch_log_group.app.name
    ecr_registry       = local.ecr_registry
    ecr_repository_url = data.aws_ecr_repository.app.repository_url
    container_name     = var.container_name
    host_port          = var.host_port
    container_port     = var.container_port
    initial_image_tag  = var.initial_image_tag
  })
  # user_data only runs on first boot, so a change must replace the instance to take effect.
  user_data_replace_on_change = true

  tags = {
    Name = "${local.name}-app"
  }

  lifecycle {
    # A new Amazon Linux release must not replace a running server on the next plan.
    # Roll it out on purpose with: terraform apply -replace=aws_instance.app
    ignore_changes = [ami]
  }
}

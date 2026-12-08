resource "aws_ecr_repository" "app" {
  name = var.project_name
  # Tags can never be overwritten: sha-<commit> always means the same image, which makes
  # deploy and rollback by tag safe. The CD workflow checks ECR before pushing (rerun rules).
  image_tag_mutability = "IMMUTABLE"
  force_delete         = var.ecr_force_delete

  image_scanning_configuration {
    scan_on_push = true # basic scan; the PR pipeline's Trivy scan is the blocking gate
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

# Keep the newest N images tagged sha-*. Every release image carries a sha- tag, so this
# bounds storage. NOTE: the semver tag (for example 1.0.3) is an alias on the same image;
# when an old sha- image expires, its semver alias disappears with it.
resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep the last ${var.ecr_keep_sha_images} sha- images"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["sha-"]
          countType     = "imageCountMoreThan"
          countNumber   = var.ecr_keep_sha_images
        }
        action = { type = "expire" }
      }
    ]
  })
}

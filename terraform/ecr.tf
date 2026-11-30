resource "aws_ecr_repository" "app" {
  for_each = toset(["frontend", "backend"])

  name                 = "${var.project_name}/${each.key}"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

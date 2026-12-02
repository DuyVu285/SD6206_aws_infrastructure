resource "aws_iam_role" "image_updater" {
  name = "${var.project_name}-image-updater"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = {
          "aws:RequestTag/eks-cluster-arn"            = aws_eks_cluster.main.arn
          "aws:RequestTag/kubernetes-namespace"       = "argocd"
          "aws:RequestTag/kubernetes-service-account" = "argocd-image-updater-controller"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "image_updater" {
  name = "read-frontend-ecr"
  role = aws_iam_role.image_updater.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["ecr:ListImages", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = aws_ecr_repository.app["frontend"].arn
      }
    ]
  })
}

resource "aws_eks_pod_identity_association" "image_updater" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "argocd"
  service_account = "argocd-image-updater-controller"
  role_arn        = aws_iam_role.image_updater.arn

  depends_on = [aws_eks_addon.platform["eks-pod-identity-agent"], aws_iam_role_policy.image_updater]
}

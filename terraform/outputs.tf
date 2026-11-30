output "aws_region" {
  description = "Region for the EKS and Systems Manager commands."
  value       = var.aws_region
}

output "vpc_id" {
  description = "VPC ID."
  value       = aws_vpc.main.id
}

output "eks_cluster_name" {
  description = "Name used by aws eks update-kubeconfig."
  value       = aws_eks_cluster.main.name
}

output "jenkins_instance_id" {
  description = "Instance ID used for a Systems Manager session."
  value       = aws_instance.jenkins.id
}

output "jenkins_namespace" {
  description = "Kubernetes namespace reserved for direct Jenkins deployments."
  value       = local.jenkins_namespace
}

output "ecr_repository_urls" {
  description = "Private ECR URLs for frontend and backend image builds."
  value       = { for name, repository in aws_ecr_repository.app : name => repository.repository_url }
}

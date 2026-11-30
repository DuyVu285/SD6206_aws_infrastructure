# SD6206 AWS infrastructure

This Terraform root provisions the AWS foundation for the todo app. It creates a VPC across two Availability Zones, an EC2 host for Jenkins, private ECR repositories for the frontend and backend, and EKS with a managed node group and the EBS CSI add-on. The Jenkins direct deployment and Argo CD demonstrations will share this EKS cluster.

The workers and Jenkins run in private subnets behind one NAT gateway. This is lab sizing, with one Jenkins host and two workers by default. EKS, EC2, EBS, NAT, and ECR usage can incur charges. [EKS pricing](https://aws.amazon.com/eks/pricing/) · [VPC pricing](https://aws.amazon.com/vpc/pricing/)

## Prepare and review a plan

1. Install Terraform and AWS CLI v2. Use the credentials or named profile issued for the lab. Confirm the account and role before planning.

   ```bash
   aws sts get-caller-identity
   ```

   The operator identity needs permission to manage the lab VPC, EC2, IAM, ECR, and EKS resources, to read the public Ubuntu AMI parameter in SSM, and to start SSM sessions. The identity that creates the cluster receives Kubernetes admin access.

2. From this repository, prepare local inputs.

   ```bash
   cd terraform
   cp -n terraform.tfvars.example terraform.tfvars
   ```

   In `terraform.tfvars`, set `aws_account_id` to the account reported above, `aws_region` to the lab region, and `operator_cidr` to the public IPv4 CIDR from which you will run `kubectl`. Use your public IP with a `/32` suffix for a single workstation. The provider checks that the AWS credentials match the configured account.

3. Initialize, validate, and review the plan.

   ```bash
   terraform init
   terraform fmt -check -recursive
   terraform validate
   terraform plan -out=tfplan
   terraform show -no-color tfplan
   ```

   Check the target account and region, availability of two Availability Zones, resource sizes, and lab cost before applying. Keep local inputs, state, and saved plans out of Git. This root uses local state for the lab. Use the same state when making changes or cleaning up.

4. Apply the reviewed plan when ready to create the resources.

   ```bash
   terraform apply tfplan
   terraform output
   ```

## Verify EKS and Jenkins

Run these commands from the same Terraform directory after apply. Use the cluster creator identity and a compatible local `kubectl`.

```bash
AWS_REGION=$(terraform output -raw aws_region)
EKS_CLUSTER=$(terraform output -raw eks_cluster_name)
JENKINS_INSTANCE=$(terraform output -raw jenkins_instance_id)
JENKINS_NAMESPACE=$(terraform output -raw jenkins_namespace)

aws eks update-kubeconfig --region "$AWS_REGION" --name "$EKS_CLUSTER"
kubectl get nodes
kubectl get pods -n kube-system
kubectl create namespace "$JENKINS_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
terraform output ecr_repository_urls
```

The Jenkins instance role can push images to the two app repositories and deploy into the Jenkins namespace. Create the namespace as the cluster operator before configuring CD. Use a MongoDB StorageClass with the EBS CSI provisioner, `ebs.csi.aws.com`, when you add the application manifests.

The instance bootstrap installs Jenkins LTS, Docker, AWS CLI, and a matching-minor `kubectl`. Use a Session Manager tunnel to open Jenkins. You need the [Session Manager client plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) and IAM permission to start the session.

```bash
aws ssm start-session --region "$AWS_REGION" --target "$JENKINS_INSTANCE" \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["8080"],"localPortNumber":["8080"]}'
```

Open `http://localhost:8080`. For the initial Jenkins password and startup logs, open an interactive session with `aws ssm start-session --region "$AWS_REGION" --target "$JENKINS_INSTANCE"`. On the instance, check `sudo cloud-init status --wait` and `sudo systemctl status jenkins docker`, then retrieve the initial password from `/var/lib/jenkins/secrets/initialAdminPassword` in your private session.

## Next AWS milestones

1. Connect Jenkins to the private GitHub repos and build both images with commit-based tags. For the assignment’s GitHub webhook demo, arrange an approved HTTPS delivery path to Jenkins. Session Manager port forwarding gives the operator a local UI connection.
2. Add EKS manifests with ECR image references, CSI-backed MongoDB storage, and the app routing. Configure and verify the Jenkins deployment.
3. Reuse Jenkins CI and configure Argo CD to sync a separate manifest path and namespace. Install Prometheus and Grafana and capture the deployment and monitoring evidence.

After assessment, plan cleanup using the state from this run. Clean up Kubernetes workloads that created load balancers or persistent volumes and remove any lab images you no longer need before deleting the infrastructure.

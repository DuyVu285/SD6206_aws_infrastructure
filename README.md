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

## Run the Jenkins pipelines

Use the Jenkins EC2 host or a trusted Linux agent with Docker, AWS CLI, kubectl, curl, and Python 3. Set up Jenkins credentials with read access to the two private GitHub repositories. AWS access on the EC2 host comes from its instance role.

1. Create a Jenkins **Pipeline** job for `DuyVu285/SD6206_msa`. Use **Pipeline script from SCM**, select Git and your app repository credential, select branch `*/master`, and set script path to `Jenkinsfile`. Adjust the parameter defaults in the pipeline files if the Terraform region, project, or cluster name differs from the lab defaults.
2. Run CI once from Jenkins. The frontend image build runs the React test and builds static assets. The backend build checks JavaScript syntax. Verify that the console shows both ECR image references with the same Git commit SHA.
3. Prepare the EKS namespace, storage class, and MongoDB Secret as the cluster operator. Run this from the AWS repo root after setting your EKS context. Create the Secret once per namespace and reuse it until the database credentials are rotated.

   ```bash
   kubectl create namespace msa-jenkins --dry-run=client -o yaml | kubectl apply -f -
   kubectl apply -f deploy/eks/storage-class.yaml

   mongo_password=$(openssl rand -hex 24)
   printf 'MONGO_INITDB_ROOT_USERNAME=todo\nMONGO_INITDB_ROOT_PASSWORD=%s\nMONGODB_URI=mongodb://todo:%s@mongo:27017/TodoApp?authSource=admin\n' \
     "$mongo_password" "$mongo_password" \
     | kubectl -n msa-jenkins create secret generic todo-mongo --from-env-file=/dev/stdin
   unset mongo_password
   ```

4. In [`deploy/eks/jenkins/kustomization.yaml`](deploy/eks/jenkins/kustomization.yaml), replace each `newName` with the corresponding ECR repository URL and each `newTag` with the Git SHA printed by CI. Commit and push that change to the AWS repo.
5. Create a second Jenkins **Pipeline** job for `DuyVu285/SD6206_aws_infrastructure`. Use **Pipeline script from SCM**, Git, the AWS repo credential, branch `*/main`, and script path `Jenkinsfile.deploy`. Run it once. The deploy job checks both ECR tags, applies the manifests, waits for the three workloads, and checks the frontend and API through an internal port-forward.
6. Set up GitHub push triggers once you have an approved HTTPS delivery path to Jenkins. Enable **GitHub hook trigger for GITScm polling** for each job. In the deploy job's Git configuration, add **Polling ignores commits in certain paths** and include these patterns. This limits the direct Jenkins job to its manifest path and shared files. [Jenkins GitHub plugin](https://plugins.jenkins.io/github/) · [Jenkins Git plugin](https://plugins.jenkins.io/git/)

   ```text
   deploy/base/.*
   deploy/eks/jenkins/.*
   Jenkinsfile\.deploy
   scripts/deploy-eks\.sh
   ```

   Session Manager on port 8080 gives you private access to the Jenkins UI. Until webhook delivery is configured, trigger builds manually to verify the pipelines.

To show the todo app in a browser, run `kubectl -n msa-jenkins port-forward service/frontend 8081:8080` and open `http://localhost:8081`. Create a todo and reload the page. The frontend Service is internal by default.

## Next AWS milestones

Reuse Jenkins CI and configure Argo CD to sync a separate manifest path and namespace. The [monitoring guide](monitoring/README.md) shows the working Docker setup and the commands to install Prometheus and Grafana on EKS and capture evidence.

After assessment, plan cleanup using the state from this run. Clean up Kubernetes workloads that created load balancers or persistent volumes and remove any lab images you no longer need before deleting the infrastructure.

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

## Deploy through Argo CD

The GitOps deployment reuses the images produced by the app's Jenkins CI job, but Argo CD—not Jenkins—reconciles the second workload in `msa-gitops`. The Application follows `main` at `deploy/eks/gitops`, automatically syncs changes, prunes resources removed from Git, and repairs live drift. Its AppProject limits the source repository, destination namespace, and resource kinds Argo CD may manage. These commands use the pinned Argo CD `v3.6.3` non-HA install for the lab.

1. Install Argo CD into the same EKS cluster and wait for its workloads.

   ```bash
   kubectl config current-context
   kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
   kubectl apply -n argocd --server-side --force-conflicts \
     -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.3/manifests/install.yaml
   kubectl -n argocd wait --for=condition=Available deployment --all --timeout=10m
   kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=10m
   kubectl -n argocd get pods
   ```

2. Give Argo CD read-only access to the private AWS repository. Use a fine-grained GitHub token with **Contents: Read-only** for this repository. The command sends the credential through standard input; it does not write it to a file or Git.

   ```bash
   read -rsp 'GitHub read-only token: ' github_token && printf '\n'
   printf 'type=git\nurl=https://github.com/DuyVu285/SD6206_aws_infrastructure.git\nusername=DuyVu285\npassword=%s\n' \
     "$github_token" \
     | kubectl -n argocd create secret generic aws-infrastructure-repo \
         --from-env-file=/dev/stdin
   kubectl -n argocd label secret aws-infrastructure-repo \
     argocd.argoproj.io/secret-type=repository
   unset github_token
   ```

3. Prepare the destination namespace, shared EBS StorageClass, and a separate MongoDB Secret. The Secret stays outside Git. Argo CD can create the namespace, but creating it first lets the Secret exist before the first application sync.

   ```bash
   kubectl create namespace msa-gitops --dry-run=client -o yaml | kubectl apply -f -
   kubectl apply -f deploy/eks/storage-class.yaml

   mongo_password=$(openssl rand -hex 24)
   printf 'MONGO_INITDB_ROOT_USERNAME=todo\nMONGO_INITDB_ROOT_PASSWORD=%s\nMONGODB_URI=mongodb://todo:%s@mongo:27017/TodoApp?authSource=admin\n' \
     "$mongo_password" "$mongo_password" \
     | kubectl -n msa-gitops create secret generic todo-mongo --from-env-file=/dev/stdin
   unset mongo_password
   ```

4. Run Jenkins CI with the updated [publishing script](https://github.com/DuyVu285/SD6206_msa/blob/master/ci/publish-ecr.sh) to publish the backend before the frontend. In [`deploy/eks/gitops/kustomization.yaml`](deploy/eks/gitops/kustomization.yaml), replace each `newName` with its ECR repository URL and set the frontend `newTag` to the full Git SHA printed by that build. The overlay copies this tag to the backend. Commit the GitOps setup files and the initial release to `main` after reviewing the rendered image references. The Jenkins deploy pipeline's path filter excludes the GitOps overlay.

   ```bash
   kubectl kustomize deploy/eks/gitops | grep 'image:'
   ```

5. Create the Application after that release commit is visible in Git. Argo CD deploys to its in-cluster Kubernetes API and will then follow later commits automatically.

   ```bash
   kubectl apply -f deploy/argocd/todo-gitops-application.yaml
   kubectl -n argocd get application todo-gitops -w
   ```

   Wait until the Application reports **Synced** and **Healthy**, then verify the Git revision, workloads, bound volume, and deployed image tags.

   ```bash
   kubectl -n argocd get application todo-gitops \
     -o custom-columns=SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision
   kubectl -n msa-gitops get deployments,statefulsets,pods,services,pvc
   kubectl -n msa-gitops get deployments frontend backend \
     -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.template.spec.containers[0].image}{"\n"}{end}'
   ```

6. Keep the Argo CD API private for the demo. Forward the UI and the todo frontend in separate terminals.

   ```bash
   kubectl -n argocd port-forward service/argocd-server 8082:443
   kubectl -n msa-gitops port-forward service/frontend 8083:8080
   ```

   Open `https://localhost:8082` and sign in as `admin`; retrieve the one-time password with `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; printf '\n'`. Open `http://localhost:8083`, create a todo, and reload it. The monitoring configuration already discovers the backend in `msa-gitops`.

## Automate GitOps releases from ECR

Install [Argo CD Image Updater v1.3.3](https://github.com/argoproj-labs/argocd-image-updater/releases/tag/v1.3.3) after the initial GitOps application is healthy and the updated Terraform configuration has been applied. Terraform associates the controller's service account with an EKS Pod Identity role that reads the frontend repository and obtains ECR authorization tokens. The controller uses this identity to refresh its ECR login.

1. From the AWS repo root, set the controller region from Terraform, then install the pinned manifest with its ECR credential helper.

   ```bash
   aws_region=$(terraform -chdir=terraform output -raw aws_region)
   kubectl -n argocd create configmap todo-image-updater-settings \
     --from-literal=region="$aws_region" --dry-run=client -o yaml | kubectl apply -f -
   kubectl apply --server-side -k deploy/argocd/image-updater
   kubectl -n argocd rollout status deployment/argocd-image-updater-controller --timeout=5m
   ```

2. Give the updater a separate fine-grained GitHub token with **Contents: Read and write** scoped to the AWS ops repository. This lab uses direct Git write-back to `main`, so the Git identity needs permission to push there. Argo CD's repository credential can stay read-only.

   ```bash
   read -rsp 'GitHub write-back token: ' github_write_token && printf '\n'
   printf 'username=DuyVu285\npassword=%s\ninsecure=false\n' "$github_write_token" \
     | kubectl -n argocd create secret generic todo-image-updater-git --from-env-file=/dev/stdin
   unset github_write_token
   ```

3. Set `imageName` in [`todo-image-updater.yaml`](deploy/argocd/todo-image-updater.yaml) to the frontend ECR repository URL from Terraform, then apply the ImageUpdater resource.

   ```bash
   kubectl apply -f deploy/argocd/todo-image-updater.yaml
   kubectl -n argocd get imageupdater todo-gitops -o yaml
   ```

4. Push an app change and let Jenkins build a new release. Jenkins publishes the immutable backend SHA first. Once the matching frontend tag arrives, Image Updater selects the newest build and commits the frontend tag into the GitOps overlay. The Kustomize replacement gives the backend the same tag during rendering. Argo CD syncs the resulting ops commit. This works without a public endpoint for Argo CD or Image Updater.

   ```bash
   kubectl -n argocd logs deployment/argocd-image-updater-controller --since=10m
   git fetch origin main
   git log -3 origin/main -- deploy/eks/gitops/kustomization.yaml
   kubectl -n argocd get application todo-gitops \
     -o custom-columns=SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision
   kubectl -n msa-gitops get deployments frontend backend \
     -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.template.spec.containers[0].image}{"\n"}{end}'
   ```

Record the Jenkins build, ECR tags, Image Updater commit, Argo CD sync revision, and both deployed images. To demonstrate rollback, temporarily remove the `ImageUpdater` custom resource, revert an automated update to a known-good release, and push the revert. Verify the synced revision before reapplying the `ImageUpdater` resource.

## Next AWS milestones

Run the Jenkins and Argo CD paths on the live EKS cluster and capture their evidence. The [monitoring guide](monitoring/README.md) shows the working Docker setup and the commands to install Prometheus and Grafana on EKS and capture evidence.

After assessment, plan cleanup using the state from this run. Clean up Kubernetes workloads that created load balancers or persistent volumes and remove any lab images you no longer need before deleting the infrastructure.

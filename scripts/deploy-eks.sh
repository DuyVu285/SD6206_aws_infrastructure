#!/usr/bin/env bash
set -euo pipefail

: "${AWS_REGION:?AWS_REGION is required}"
: "${PROJECT_NAME:?PROJECT_NAME is required}"
: "${EKS_CLUSTER_NAME:?EKS_CLUSTER_NAME is required}"

namespace=msa-jenkins
work_dir=$(mktemp -d)
port_forward_pid=''

cleanup() {
  if [[ -n $port_forward_pid ]]; then
    kill "$port_forward_pid" 2>/dev/null || true
    wait "$port_forward_pid" 2>/dev/null || true
  fi
  rm -f -- "$work_dir/manifests.yaml" "$work_dir/kubeconfig" "$work_dir/port-forward.log"
  rmdir -- "$work_dir"
}
trap cleanup EXIT

export KUBECONFIG="$work_dir/kubeconfig"
manifests="$work_dir/manifests.yaml"
port_forward_log="$work_dir/port-forward.log"

kubectl kustomize deploy/eks/jenkins > "$manifests"
account=$(aws sts get-caller-identity --region "$AWS_REGION" --query Account --output text)
registry="$account.dkr.ecr.$AWS_REGION.amazonaws.com"
release_tag=''

for component in frontend backend; do
  repository="$PROJECT_NAME/$component"
  prefix="$registry/$repository:"
  mapfile -t images < <(awk -v prefix="$prefix" '
    { key = ($1 == "-" ? 2 : 1) }
    $key == "image:" && index($(key + 1), prefix) == 1 { print $(key + 1) }
  ' "$manifests")
  if [[ ${#images[@]} -ne 1 ]]; then
    printf 'Set the %s image in deploy/eks/jenkins/kustomization.yaml to the ECR image from CI.\n' "$component" >&2
    exit 1
  fi

  tag=${images[0]##*:}
  if [[ ! $tag =~ ^[0-9a-f]{40}$ || -n $release_tag && $tag != "$release_tag" ]]; then
    printf 'Both app images must use the same full Git commit SHA tag.\n' >&2
    exit 1
  fi
  release_tag=$tag
  aws ecr describe-images --region "$AWS_REGION" --repository-name "$repository" \
    --image-ids "imageTag=$tag" --query 'imageDetails[0].imageDigest' --output text
done

aws eks update-kubeconfig --region "$AWS_REGION" --name "$EKS_CLUSTER_NAME"
kubectl --namespace "$namespace" get secret todo-mongo -o name
kubectl --namespace "$namespace" apply -f "$manifests"
kubectl --namespace "$namespace" rollout status statefulset/mongo --timeout=300s
kubectl --namespace "$namespace" rollout status deployment/backend --timeout=300s
kubectl --namespace "$namespace" rollout status deployment/frontend --timeout=300s
kubectl --namespace "$namespace" get pods,services,pvc

kubectl --namespace "$namespace" port-forward --address 127.0.0.1 service/frontend :8080 \
  > "$port_forward_log" 2>&1 &
port_forward_pid=$!

for ((attempt = 1; attempt <= 15; attempt++)); do
  port=$(sed -nE 's/^Forwarding from 127\.0\.0\.1:([0-9]+) -> .*/\1/p' "$port_forward_log")
  if [[ -n $port ]] \
    && curl -fsS --max-time 3 "http://127.0.0.1:$port/" >/dev/null \
    && curl -fsS --max-time 3 "http://127.0.0.1:$port/api" \
      | python3 -c 'import json, sys; body = json.load(sys.stdin); sys.exit(0 if body.get("success") is True and isinstance(body.get("data"), list) else 1)'; then
    printf 'EKS smoke check passed for app release %s.\n' "$release_tag"
    exit 0
  fi
  if ! kill -0 "$port_forward_pid" 2>/dev/null; then
    break
  fi
  sleep 2
done

printf 'EKS smoke check failed for app release %s.\n' "$release_tag" >&2
cat "$port_forward_log" >&2
exit 1

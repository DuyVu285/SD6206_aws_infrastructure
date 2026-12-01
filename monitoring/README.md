# Docker and EKS monitoring

Prometheus scrapes the Express backend's internal `/metrics` endpoint. Grafana shows API traffic, p95 latency, backend availability, process CPU, and resident memory. The EKS configuration also collects Kubernetes node, pod, container, and workload metrics with kubelet/cAdvisor, node exporter, and kube-state-metrics.

## Run the Docker stack locally

From the AWS infrastructure repo root:

```bash
docker compose -f monitoring/local/compose.yaml up -d --build
docker compose -f monitoring/local/compose.yaml ps
docker compose -f monitoring/local/compose.yaml stats --no-stream
```

Compose builds the two release images from the app clone at `../kubernetes/src`. If yours is elsewhere, set `APP_SOURCE_DIR` to the absolute path of its `src` directory. The stack uses named volumes for MongoDB, Prometheus, and Grafana.

| Open locally | What to look for |
| --- | --- |
| `http://localhost:3003` | Create a todo and reload the page. This is a separate local lab database. |
| `http://localhost:9090/targets` | The `todo-backend` scrape target reports **UP**. |
| `http://localhost:3002/d/todo-overview` | Dashboard panels populate with backend metrics. Generate a few API requests and give Prometheus time to scrape. |

The local UIs bind to loopback and Grafana allows anonymous viewing for this Docker demo. The backend and MongoDB listen only on the Compose network. Use `docker compose stats` for Docker container resource usage and the dashboard for Node.js process resource usage.

## Install monitoring on AWS EKS

Use the EKS cluster operator identity. From the AWS infrastructure repo root, check the Kubernetes context and create the Grafana admin Secret once for the selected cluster.

```bash
kubectl config current-context
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -

grafana_password=$(openssl rand -hex 24)
printf 'admin-user=admin\nadmin-password=%s\n' "$grafana_password" \
  | kubectl -n monitoring create secret generic grafana-admin --from-env-file=/dev/stdin
unset grafana_password
```

Install the pinned [kube-prometheus-stack chart](https://github.com/prometheus-community/helm-charts/tree/kube-prometheus-stack-94.0.0/charts/kube-prometheus-stack), register the app scrape target, and import the same dashboard.

```bash
helm upgrade --install monitoring oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack \
  --version 94.0.0 --namespace monitoring --timeout 10m --wait \
  -f monitoring/eks/values.yaml

kubectl apply -f monitoring/eks/todo-servicemonitor.yaml
kubectl -n monitoring create configmap todo-overview-dashboard \
  --from-file=todo-overview.json=monitoring/dashboards/todo-overview.json \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring label configmap todo-overview-dashboard grafana_dashboard=1 --overwrite
```

In separate terminals, open private tunnels to Grafana and Prometheus:

```bash
kubectl -n monitoring port-forward service/monitoring-grafana 3004:80
kubectl -n monitoring port-forward service/monitoring-kube-prometheus-prometheus 9091:9090
```

- Open `http://localhost:3004/d/todo-overview`. Sign in as `admin` using the password in the `grafana-admin` Secret. Retrieve it only in your private terminal.
- Open `http://localhost:9091/targets`. Check kubelet, node exporter, and kube-state-metrics. The todo target appears once the updated application and labeled backend Service are deployed.
- Capture the app dashboard and a built-in Kubernetes dashboard scoped to the app namespace for the assessor. The Helm values turn off scrapes for EKS-managed control-plane components and keep two days of lab metrics on ephemeral storage.

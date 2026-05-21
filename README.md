# E-commerce Microservices on AWS EKS

This personal project demonstrates how to deploy a microservices-based e-commerce application on AWS using modern DevOps practices.

## 🚀 Tech Stack

- **Infrastructure**: AWS EKS, Terraform
- **CI/CD**: Jenkins, ArgoCD, GitHub
- **GitOps**: ArgoCD
- **Containerization**: Docker, Kubernetes
- **Monitoring**: Prometheus, Grafana, Blackbox Exporter
- **Logging**: Loki, Promtail
- **Alerting**: Alertmanager (email/slack notifications)

## 🔧 Setup & Installation

### Prerequisites

- Docker, AWS CLI, kubectl, eksctl
- Jenkins with Kubernetes CLI plugin
- AWS IAM credentials configured on Jenkins agent

### 1. Provision EKS Cluster

Infrastructure is managed via Jenkins pipeline using `Jenkinsfile.terraform`.

**Multi-environment support**: Separate EKS clusters for dev and prod, each with its own tfvars.

1. Create a Jenkins pipeline job with script path: `Jenkinsfile.terraform`
2. Build with parameters:
   - `ENVIRONMENT = dev` or `prod`
   - `TF_ACTION = apply`
   - `TF_DIR = terraform`
   - `AUTO_APPROVE = false` (requires manual approval)

Environment configs are in `terraform/environments/`:
| File | Purpose |
|------|---------|
| `dev.tfvars` | Dev cluster — 2 nodes, t2.medium |
| `prod.tfvars` | Prod cluster — 3-5 nodes, t2.large |
| `dev-backend.hcl` | Dev state backend config |
| `prod-backend.hcl` | Prod state backend config |

4. Update kubeconfig after clusters are created:

```bash
# Add dev cluster context
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-dev --alias dev

# Add prod cluster context
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-prod --alias prod
```

5. Managing multiple clusters:

```bash
# List all contexts
kubectl config get-contexts

# Switch to dev cluster
kubectl config use-context dev

# Switch to prod cluster
kubectl config use-context prod

# Run command on a specific cluster without switching
kubectl get pods -n webapps-dev --context=dev
kubectl get pods -n webapps-prod --context=prod
```

### 2. Grant Jenkins Access to EKS Clusters

Jenkins needs IAM + Kubernetes RBAC permissions on each cluster.

**Step 1**: Find the IAM identity used by Jenkins agent:

```bash
aws sts get-caller-identity
```

**Step 2**: Add IAM identity to each cluster's `aws-auth` ConfigMap:

```bash
# On dev cluster
kubectl config use-context dev
kubectl edit configmap aws-auth -n kube-system
```

Add under `mapUsers` (IAM User) or `mapRoles` (IAM Role):

```yaml
mapUsers: |
  - userarn: arn:aws:iam::<ACCOUNT_ID>:user/<JENKINS_USER>
    username: jenkins
    groups: []

# OR for IAM Role:
mapRoles: |
  - rolearn: arn:aws:iam::<ACCOUNT_ID>:role/<JENKINS_ROLE>
    username: jenkins
    groups: []
```

Repeat for prod cluster (`kubectl config use-context prod`).

**Step 3**: Bind `cluster-admin` role to the Jenkins username on each cluster:

```bash
# Dev cluster
kubectl config use-context dev
kubectl create clusterrolebinding jenkins-admin \
  --clusterrole=cluster-admin \
  --user=jenkins

# Prod cluster
kubectl config use-context prod
kubectl create clusterrolebinding jenkins-admin \
  --clusterrole=cluster-admin \
  --user=jenkins
```

### 3. Setup Kubernetes RBAC

Create namespace, service account, role & assign role and create a secret for service account.

### 3. Deploy Application

Setup Jenkins to connect with GitHub repo, Dockerhub, EKS cluster.

Run Jenkins pipeline (`Jenkinsfile`) to build, push image & deploy to EKS.

### 4. Destroy Infrastructure

Build `Jenkinsfile.terraform` job with parameter `TF_ACTION = destroy`.

## � ArgoCD (GitOps CD)

ArgoCD handles continuous delivery by syncing Kubernetes manifests from Git to the EKS cluster.

### Install via Jenkins

1. Create a Jenkins pipeline job with script path: `Jenkinsfile.argocd`
2. Build with parameter `ACTION = install`

### Configure

ArgoCD manages **two environments** with separate Applications:

| Application | Overlay Path | Namespace | Sync Policy |
|-------------|-------------|-----------|-------------|
| `e-commerce-dev` | `kustomize/overlays/dev` | `webapps-dev` | Auto (prune + selfHeal) |
| `e-commerce-prod` | `kustomize/overlays/prod` | `webapps-prod` | Manual (requires approval) |

Kustomize overlays customize the base manifests per environment:
- **Dev**: 1 replica per service, lower resource limits
- **Prod**: 2-3 replicas per service, higher resource limits

**CI Flow**: Jenkins builds → updates image tag in `kustomize/base/` → ArgoCD auto-syncs dev → manually sync prod when ready.

### Access ArgoCD UI

```bash
kubectl get svc -n argocd argocd-server -w
```

When `EXTERNAL-IP` is assigned, open `https://<EXTERNAL-IP>` in browser.

Get initial admin password:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

Username: `admin`

### Uninstall

Build `Jenkinsfile.argocd` job with parameter `ACTION = uninstall`.

## �📊 Monitoring & Alerting

The monitoring stack is deployed via Jenkins pipeline (`Jenkinsfile.monitoring`) or manually using the deploy script.

### Components

| Component | Purpose |
|-----------|---------|
| **Prometheus** | Metrics collection & alerting engine |
| **Grafana** | Dashboards & visualization (LoadBalancer) |
| **AlertManager** | Alert routing & notification |
| **kube-state-metrics** | Kubernetes object metrics |
| **Node Exporter** | Node-level metrics (CPU/RAM/Disk) |
| **Blackbox Exporter** | Endpoint uptime monitoring (HTTP/gRPC/TCP) |

### Install via Jenkins

1. Create a Jenkins pipeline job with script path: `Jenkinsfile.monitoring`
2. Build with parameter `ACTION = install`

### Install manually

```bash
chmod +x monitoring/deploy.sh
./monitoring/deploy.sh
```

### Uninstall

```bash
./monitoring/deploy.sh uninstall
```

### Access Grafana

```bash
kubectl get svc -n monitoring kube-prometheus-stack-grafana -w
```

When `EXTERNAL-IP` is assigned, open `http://<EXTERNAL-IP>` in browser.

Default credentials: `admin` / `admin`

### Access Prometheus (port-forward only)

```bash
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090
```

Open `http://localhost:9090`

## 📄 Logging

| Component | Purpose |
|-----------|---------|
| **Loki** | Log aggregation & storage |
| **Promtail** | Log collector (DaemonSet on every node) |

Loki + Promtail collects logs from all pods across the cluster.

Query logs in Grafana:

1. Go to **Explore** → select **Loki** datasource
2. Example queries:

```logql
# All logs from webapps namespace
{namespace="webapps"}

# Logs from a specific service
{namespace="webapps", pod=~"frontend.*"}

# Filter by keyword
{namespace="webapps"} |= "error"
```

## 🎥 Demo

🛍️ Application Interface

![Screenshot homepage](/images/app_home.png)

![Screenshot cart](/images/order.png)

🔄 CI/CD Pipeline

![CI/CD Pipeline](/images/jenkins_pipeline.png)


☸️ Kubernetes Workloads

![kubernetes pod svc](/images/pod_svc.png)


📈 Monitoring Dashboard

![grafana cluster](/images/grafana_cluster.png)

![grafana node](/images/grafana_node.png)

🔔 Alert Notification


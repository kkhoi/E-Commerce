# E-commerce Microservices on AWS EKS

This personal project demonstrates how to deploy a microservices-based e-commerce application (Google's **Online Boutique** — 11 microservices + Redis) on AWS using modern DevOps practices. This repository is **infrastructure + GitOps only** — it has no application source code. Container images are pulled from public registries; manifests live under [kustomize/base/](kustomize/base/).

## 🚀 Tech Stack

- **Infrastructure**: AWS EKS, Terraform
- **CI/CD**: Jenkins (multiple pipeline jobs, agent label `agent3`)
- **GitOps**: ArgoCD
- **Containerization**: Docker, Kubernetes (Kustomize)
- **Monitoring**: Prometheus, Grafana, Blackbox Exporter (via kube-prometheus-stack)
- **Logging**: Loki, Promtail
- **Alerting**: AlertManager (Slack receiver live via webhook secret; email/SMTP still stubbed)

## 🗂 Repository Layout

| Path | Purpose |
|------|---------|
| [terraform/](terraform/) | Root Terraform module (VPC, subnets, EKS cluster + node group, IAM, SGs). Multi-env via tfvars + backend files in [terraform/environments/](terraform/environments/) |
| [kustomize/base/](kustomize/base/) | Plain Kubernetes manifests for every service, wired by [kustomization.yml](kustomize/base/kustomization.yml). No overlays yet |
| [argocd/application.yaml](argocd/application.yaml) | Single ArgoCD `Application` (`e-commerce`) syncing `kustomize/base` → `webapps-dev` |
| [monitoring/](monitoring/) | Helm values + extra manifests (alerts, dashboards, ServiceMonitors); installed by [monitoring/deploy.sh](monitoring/deploy.sh) or `Jenkinsfile.monitoring` |
| [config/dev/](config/dev/) | One-time RBAC bootstrap for the Jenkins ServiceAccount |
| [jenkins/](jenkins/) | Custom Jenkins controller image + agent provisioning script |
| `Jenkinsfile*` | Pipeline definitions — one file per workflow (see below) |
| `docker-compose*.yml` | Local Docker Compose for the app (`docker-compose.yml`) and for running the Jenkins controller (`docker-compose.jenkins.yml`) |

## 🔁 End-to-End Flow

```
 Terraform  →  Jenkins  →  ArgoCD  →  Prometheus / Grafana / Loki
 (EKS)        (apply manifests       (continuous              (observe)
               + bootstrap stack)     sync from Git)
```

Each layer is driven by a dedicated `Jenkinsfile.*`.

The per-service branches (`frontend`, `adservice`, `cartservice`, etc.) now use a Jenkins Shared Library entrypoint at [vars/buildServicePipeline.groovy](c:\Users\knguyen308\Documents\MY-PROJECT\E-Commerce\vars\buildServicePipeline.groovy) instead of carrying the full Docker build/push/update pipeline inline.

## 🔧 Setup & Installation

### Prerequisites

- Docker, AWS CLI, kubectl, helm
- Jenkins controller + agent (label `agent3`) with AWS credentials (instance profile or shared creds permitting `eks:DescribeCluster` + `sts:GetCallerIdentity`), `kubectl`, `terraform`, `helm` installed
- Jenkins credentials configured:
  - `github-dxc` — username/password (or PAT) for the GitHub Enterprise repo (used by `Jenkinsfile.argocd`)
- Jenkins Global Shared Library configured:
  - Name: `e-commerce-shared`
  - Default version: `main`
  - Source: this same repository (`https://github.dxc.com/knguyen308/E-Commerce.git`)
- An S3 bucket for Terraform remote state (referenced by the backend `.hcl` files)

Service branches call the library with a minimal wrapper like this:

```groovy
@Library('e-commerce-shared@main') _

buildServicePipeline(
    serviceName: 'frontend',
    buildContext: 'frontend/.'
)
```

### 1. Provision EKS Cluster

There are **three Terraform pipelines** in the repo. Pick the one that fits how you want to run:

| Pipeline file | When to use | Notes |
|---------------|-------------|-------|
| [Jenkinsfile.terraform](Jenkinsfile.terraform) | Generic, env-agnostic | Reads `terraform.tfvars` if present; backend configured at `init` time outside the pipeline |
| [Jenkinsfile.terraform.dev](Jenkinsfile.terraform.dev) | Dev cluster | Auto-loads `environments/dev-backend.hcl` + `environments/dev.tfvars` |
| [Jenkinsfile.terraform.prod](Jenkinsfile.terraform.prod) | Prod cluster | Auto-loads `environments/prod-backend.hcl` + `environments/prod.tfvars` |

**Common parameters** (all three pipelines):
| Parameter | Default | Description |
|-----------|---------|-------------|
| `TF_ACTION` | `apply` | `apply` or `destroy` |
| `TF_DIR` | `terraform` | Working directory inside the repo |
| `AUTO_APPROVE` | `false` | Skip the manual `input` step before apply/destroy |
| `CHECK_TF_FMT` | `false` | Run `terraform fmt -check -recursive` and fail if not compliant |

Environment configs in [terraform/environments/](terraform/environments/):

| File | Cluster | Sizing |
|------|---------|--------|
| `dev.tfvars` | `shoppingapp-dev` | 3 nodes, `t2.medium`, VPC `10.0.0.0/16`, 2 subnets |
| `prod.tfvars` | `shoppingapp-prod` | 3–5 nodes (min 2, desired 3, max 5), `t2.large`, VPC `10.1.0.0/16`, 3 subnets |
| `dev-backend.hcl` | — | S3 state backend for dev |
| `prod-backend.hcl` | — | S3 state backend for prod |

After clusters are created, wire up local kubeconfig:

```bash
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-dev  --alias dev
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-prod --alias prod

kubectl config get-contexts
kubectl get pods -n webapps-dev --context=dev
```

> **Destroy order matters.** `terraform/main.tf` has a `null_resource.cleanup_eks_residual` with a destroy-time provisioner that cleans up ENIs / ELBs / SGs that AWS leaves behind after EKS is removed. This runs automatically before the VPC is destroyed. Don't `terraform destroy -target` pieces out of order or you'll strand resources.

### 2. Setup Kubernetes RBAC (one-time, per cluster)

Bootstrap the namespace, ServiceAccount, Role, RoleBinding, and token Secret that Jenkins uses to deploy:

```bash
cd config/dev
bash setup.sh
```

What `setup.sh` does today (see [config/dev/setup.sh](config/dev/setup.sh)):

1. `aws eks update-kubeconfig --name shoppingapp-dev`
2. Creates namespace `webapps-dev`
3. Applies `svc.yml` (ServiceAccount `jenkins`), `role.yml` (namespaced `app-role`), `sec.yml` (long-lived token secret)
4. Creates a `cluster-admin` ClusterRoleBinding for the Jenkins SA

> ⚠️ **Security note.** The script currently binds the Jenkins SA to **`cluster-admin`**, which is way more than what the namespaced `app-role` actually grants. Apply [config/dev/bind.yml](config/dev/bind.yml) and remove the cluster-admin binding if you want least-privilege. The script also applies `role.yml` twice (harmless but redundant).

### 3. Deploy Application

The app deploy pipeline is intentionally tiny — it just runs `kubectl apply -k kustomize/base/` against the dev cluster:

1. Create a Jenkins job with script path: [Jenkinsfile](Jenkinsfile)
2. Build (no parameters)

In a GitOps setup, prefer letting **ArgoCD** sync the manifests (see next section) and use this pipeline only for first-time bootstrap.

To deploy manually from your laptop:

```bash
kubectl apply -k kustomize/base/    # creates everything in namespace webapps-dev
kubectl get pods,svc -n webapps-dev
```

### 4. Destroy Infrastructure

Run the matching Terraform pipeline with `TF_ACTION = destroy` (and approve at the input gate, unless `AUTO_APPROVE=true`).

## 🚢 ArgoCD (GitOps CD)

ArgoCD continuously syncs the manifests in [kustomize/base/](kustomize/base/) from Git to the EKS cluster.

### Install via Jenkins

1. Create a Jenkins pipeline job with script path: [Jenkinsfile.argocd](Jenkinsfile.argocd)
2. Build with parameter `ACTION = install`

The pipeline installs ArgoCD (`stable` manifests), patches `argocd-server` to `LoadBalancer`, creates the `webapps-dev` namespace, registers the GitHub Enterprise repo credential (`github-dxc`), and applies `argocd/application.yaml`.

### Current ArgoCD configuration

Only **one** Application exists today — see [argocd/application.yaml](argocd/application.yaml):

| Application | Source path | Destination namespace | Sync policy |
|-------------|-------------|----------------------|-------------|
| `e-commerce` | `kustomize/base` | `webapps-dev` | Automated (prune + selfHeal), `CreateNamespace=true` |

> **Aspirational vs. implemented.** A second prod Application with a `kustomize/overlays/prod` overlay (manual sync, more replicas) is a planned next step but **not yet built** — there are no overlays under `kustomize/` and only one `shoppingapp-dev` cluster is wired up end-to-end.

### Access ArgoCD UI

```bash
kubectl get svc -n argocd argocd-server -w
```

When `EXTERNAL-IP` is assigned, open `https://<EXTERNAL-IP>` in your browser.

Initial admin password:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

Username: `admin`

### Uninstall

Build `Jenkinsfile.argocd` with `ACTION = uninstall`.

## 📊 Monitoring & Alerting

The monitoring stack is deployed via Jenkins pipeline ([Jenkinsfile.monitoring](Jenkinsfile.monitoring)) or manually with [monitoring/deploy.sh](monitoring/deploy.sh). Everything lands in the `monitoring` namespace.

### Components

| Component | Purpose |
|-----------|---------|
| **Prometheus** | Metrics collection & alerting engine (15 d retention, `emptyDir` — see note) |
| **Grafana** | Dashboards & visualization (exposed via `LoadBalancer`, dashboards auto-loaded from ConfigMaps) |
| **AlertManager** | Alert routing & notification (three Slack receivers live; webhook mounted from a Secret) |
| **kube-state-metrics** | Kubernetes object metrics |
| **Node Exporter** | Node-level metrics (CPU/RAM/Disk) |
| **Blackbox Exporter** | Endpoint uptime monitoring (HTTP/gRPC/TCP) |
| **Loki + Promtail** | Log aggregation + per-node log collector |

What gets applied on top of the Helm charts (see [monitoring/](monitoring/)):

- [alerts/webapps-alerts.yaml](monitoring/alerts/webapps-alerts.yaml) — PrometheusRules for the app
- [service-monitors/webapps-monitors.yaml](monitoring/service-monitors/webapps-monitors.yaml) — ServiceMonitors / PodMonitors
- [dashboards/](monitoring/dashboards/) — Grafana dashboards (labelled `grafana_dashboard=1` so the sidecar picks them up)

> ⚠️ **No persistence by default.** Prometheus and Loki both run on `emptyDir`. Metrics/logs are lost on pod restart. To enable PVCs, install the EBS CSI driver and uncomment the `storageSpec` / `persistence` blocks in [helm-values/kube-prometheus-stack-values.yaml](monitoring/helm-values/kube-prometheus-stack-values.yaml) and [helm-values/loki-stack-values.yaml](monitoring/helm-values/loki-stack-values.yaml).

### Install via Jenkins

1. Create a Jenkins pipeline job with script path: [Jenkinsfile.monitoring](Jenkinsfile.monitoring)
2. Build with parameter `ACTION = install`

### Install manually

```bash
chmod +x monitoring/deploy.sh
./monitoring/deploy.sh                # install (idempotent)
./monitoring/deploy.sh uninstall      # tear down (also accepts: remove | delete)
```

### Access Grafana

```bash
kubectl get svc -n monitoring kube-prometheus-stack-grafana -w
```

When `EXTERNAL-IP` is assigned, open `http://<EXTERNAL-IP>` in your browser.

Default credentials: `admin` / `admin` — **change these before exposing externally.** The admin password lives in [monitoring/helm-values/kube-prometheus-stack-values.yaml](monitoring/helm-values/kube-prometheus-stack-values.yaml); for anything beyond a personal sandbox, source it from a Kubernetes Secret (`grafana.admin.existingSecret`) or AWS Secrets Manager.

### Access Prometheus (port-forward only)

Prometheus is not exposed externally (it stays `ClusterIP`), so reach it via port-forward.

**From your local machine:**

```bash
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090
```

Open `http://localhost:9090`.

**From a remote host (e.g. an EC2 Jenkins agent / bastion):** bind the forward to all interfaces so it's reachable off-box:

```bash
kubectl port-forward --address 0.0.0.0 -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090
```

Then either open `http://<EC2_PUBLIC_IP>:9090` (requires opening port `9090` in the instance's security group — restrict the source to your IP), or, preferably, keep the plain `127.0.0.1` port-forward and reach it through an SSH tunnel from your laptop (no extra ports to open):

```bash
ssh -i <key.pem> -L 9090:localhost:9090 ubuntu@<EC2_PUBLIC_IP>   # then open http://localhost:9090
```

### Enabling alert notifications

`AlertManager` routes are configured in [helm-values/kube-prometheus-stack-values.yaml](monitoring/helm-values/kube-prometheus-stack-values.yaml) with three receivers (`default-receiver`, `critical-receiver`, `webapps-receiver`), all posting to **Slack**. The webhook URL is read from a mounted Secret (never committed) — create it before deploying:

```bash
kubectl create secret generic alertmanager-slack -n monitoring \
  --from-literal=webhook-url='https://hooks.slack.com/services/XXX/YYY/ZZZ'
```

Email/SMTP delivery is scaffolded in `global` but left commented out — uncomment `smtp_*` and add an email receiver to enable it.

## 📄 Logging

| Component | Purpose |
|-----------|---------|
| **Loki** | Log aggregation & storage |
| **Promtail** | Log collector (DaemonSet on every node) |

Loki + Promtail collects logs from all pods across the cluster. Loki is wired into Grafana as a datasource automatically by the kube-prometheus-stack values file.

Query logs in Grafana:

1. Go to **Explore** → select **Loki** datasource
2. Example queries (adjust the namespace label to match your app — `webapps-dev` today):

```logql
# All logs from the app namespace
{namespace="webapps-dev"}

# Logs from a specific service
{namespace="webapps-dev", pod=~"frontend.*"}

# Filter by keyword
{namespace="webapps-dev"} |= "error"
```

## 🧪 Local Development

[docker-compose.yml](docker-compose.yml) lets you spin up the full Online Boutique stack locally (you need to build the service images first — they reference bare image names like `frontend`, `cartservice`, etc.). Open the frontend on `http://localhost:8000`.

[docker-compose.jenkins.yml](docker-compose.jenkins.yml) builds and runs the custom Jenkins controller image from [jenkins/](jenkins/) (controller on `:8080`, agent JNLP on `:50000`).

## ⚠️ Known Gaps / Roadmap

These are documented intentionally so they don't get rediscovered later:

- **No Kustomize overlays** — `kustomize/overlays/{dev,prod}` is planned but not built; both ArgoCD and the deploy Jenkinsfile point at `kustomize/base/`.
- **Single ArgoCD Application** — only `e-commerce` (dev) exists; the prod Application + cluster aren't wired up.
- **Jenkins SA is `cluster-admin`** — see RBAC section.
- **No persistence** for Prometheus / Loki / Grafana — `emptyDir` everywhere.
- **AlertManager email/SMTP** is still stubbed (commented out) — the three Slack receivers are live (webhook mounted from the `alertmanager-slack` Secret).
- **No NetworkPolicies, ResourceQuotas, or LimitRanges** on the app namespace.
- **Image tags are mutable** — centralized in [kustomize/base/kustomization.yml](kustomize/base/kustomization.yml) via the `images:` transformer and auto-bumped by `buildServicePipeline` (commit-back to `main` after each service build). Still not SHA-pinned, and ArgoCD Image Updater is not wired up (the pipeline's commit-back is what advances tags).
## 🎥 Demo

> Screenshots come from a live `shoppingapp-dev` deployment and follow the pipeline end-to-end: infrastructure → CI/CD → GitOps → app → observability. Commented-out image tags mark shots still being captured — drop a file with the matching name into [images/](images/) and uncomment.

### 🏗️ Infrastructure — Terraform → EKS

EKS cluster `shoppingapp-dev` (Active) with its managed node group, provisioned by the Jenkins Terraform pipeline:

<!-- ![EKS cluster and node group in AWS Console](/images/eks_cluster.png) -->

### 🔄 CI/CD — Jenkins

A `buildServicePipeline` run on agent `agent3` — *Build & Tag → Push → Update Manifest on Main*:

![Jenkins build pipeline](/images/jenkins_pipeline.png)

The resulting auto-bump commit on `main` (`chore(<svc>): update image to N [skip ci]`), which ArgoCD then picks up:

<!-- ![Automated image-bump commit on main](/images/git_autobump.png) -->

### 🚢 GitOps — ArgoCD

The `e-commerce` Application **Synced + Healthy**, with the full resource tree deployed into `webapps-dev`:

![ArgoCD application synced and healthy](/images/argocd_app.png)

### 🛍️ Application — Online Boutique

Storefront home page and cart / checkout flow (`frontend` exposed via a `LoadBalancer` Service):

![Online Boutique home page](/images/app_home.png)

![Cart and checkout](/images/app_cart.png)

### 📈 Monitoring — Grafana Dashboards

Custom **Online Boutique – Webapps Overview** dashboard — running / not-ready pods, restarts, deployments, services, active alerts, and CPU / memory per pod:

![Custom webapps overview dashboard](/images/grafana_webapps_overview.png)

Custom **Online Boutique – Endpoint Status** dashboard — per-endpoint probe duration, frontend HTTP response time, and probe success rate from Blackbox Exporter:

![Custom endpoint status dashboard](/images/grafana_endpoint_status.png)

Cluster-wide compute resources — CPU / memory utilisation vs. requests & limits, broken down by namespace (`webapps-dev`, `monitoring`, `argocd`, `kube-system`):

![Grafana cluster compute resources by namespace](/images/grafana_cluster.png)

Per-node view — pod CPU usage against the node's capacity / allocatable, with per-pod requests & limits:

![Grafana per-node pod compute resources](/images/grafana_node.png)

### 📄 Logging — Loki

Grafana **Explore** with the Loki datasource — `{namespace="webapps-dev"} |= "error"` surfacing a real checkout error with full structured context (request id, path, session):

![Loki logs in Grafana Explore](/images/loki_logs.png)

### 🔔 Alerting

The `webapps-dev` PrometheusRules loaded in the Prometheus UI — here `FrontendDown` is **FIRING** (critical, frontend has 0 ready pods):

![Prometheus alert rules with FrontendDown firing](/images/prometheus_alerts.png)

The same alerts delivered to Slack (`#monitoring`) via the AlertManager Slack receiver — `FrontendDown` (critical) and `KubeCPUOvercommit` (warning):

![Alert notifications in Slack](/images/alert_notification.png)


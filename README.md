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
| [jenkins/](jenkins/) | Custom Jenkins controller image + agent provisioning script |
| `Jenkinsfile*` | Pipeline definitions — one file per workflow (see below) |
| `local/` | Local Docker Compose for the app (`local/docker-compose.yml`) and for running the Jenkins controller (`local/docker-compose.jenkins.yml`) |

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
- Jenkins controller + agent (label `agent3`) running on EC2 with an **attached IAM role (instance profile)** permitting `eks:DescribeCluster` + `sts:GetCallerIdentity` (no static keys), plus `kubectl`, `terraform`, `helm` installed
- Jenkins credentials configured:
  - `github-person` — username/password (or PAT) for the `github.com/kkhoi/E-Commerce` repo (used by `Jenkinsfile.argocd`)
- Jenkins Global Shared Library configured:
  - Name: `e-commerce-shared`
  - Default version: `main`
  - Source: this same repository (`https://github.com/kkhoi/E-Commerce.git`)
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

> **Cluster auth.** Pipelines reach the cluster with **AWS IAM** (`aws eks update-kubeconfig` using the agent's identity) — no Kubernetes ServiceAccount token or `kubeconfig` credential is involved. The `agent3` EC2 instance has an **attached IAM role (instance profile)**, so there are no static keys.

### 2. Deploy Application

The app deploy pipeline is intentionally tiny — it just runs `kubectl apply -k kustomize/base/` against the dev cluster:

1. Create a Jenkins job with script path: [Jenkinsfile](Jenkinsfile)
2. Build (no parameters)

In a GitOps setup, prefer letting **ArgoCD** sync the manifests (see next section) and use this pipeline only for first-time bootstrap.


### 3. Destroy Infrastructure

Run the matching Terraform pipeline with `TF_ACTION = destroy` (and approve at the input gate, unless `AUTO_APPROVE=true`).

## 🚢 ArgoCD (GitOps CD)

ArgoCD continuously syncs the manifests in [kustomize/base/](kustomize/base/) from Git to the EKS cluster.

### Install via Jenkins

1. Create a Jenkins pipeline job with script path: [Jenkinsfile.argocd](Jenkinsfile.argocd)
2. Build with parameter `ACTION = install`

The pipeline installs ArgoCD (`stable` manifests), patches `argocd-server` to `LoadBalancer`, creates the `webapps-dev` namespace, registers the GitHub repo credential (`github-person`), and applies `argocd/application.yaml`.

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


### Access Grafana

```bash
kubectl get svc -n monitoring kube-prometheus-stack-grafana -w
```

When `EXTERNAL-IP` is assigned, open `http://<EXTERNAL-IP>` in your browser.

Default credentials: `admin` / `admin` — **change these before exposing externally.** The admin password lives in [monitoring/helm-values/kube-prometheus-stack-values.yaml](monitoring/helm-values/kube-prometheus-stack-values.yaml); for anything beyond a personal sandbox, source it from a Kubernetes Secret (`grafana.admin.existingSecret`) or AWS Secrets Manager.

### Access Prometheus (port-forward only)

Prometheus is not exposed externally (it stays `ClusterIP`), so reach it via port-forward.


**From a remote host (e.g. an EC2 Jenkins agent / bastion):** bind the forward to all interfaces so it's reachable off-box:

```bash
kubectl port-forward --address 0.0.0.0 -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090
```

Then either open `http://<EC2_PUBLIC_IP>:9090`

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

[local/docker-compose.yml](local/docker-compose.yml) lets you spin up the full Online Boutique stack locally (you need to build the service images first — they reference bare image names like `frontend`, `cartservice`, etc.). Open the frontend on `http://localhost:8000`.

[local/docker-compose.jenkins.yml](local/docker-compose.jenkins.yml) builds and runs the custom Jenkins controller image from [jenkins/](jenkins/) (controller on `:8080`, agent JNLP on `:50000`).

## ⚠️ Known Gaps / Roadmap

These are documented intentionally so they don't get rediscovered later:

- **No Kustomize overlays** — `kustomize/overlays/{dev,prod}` is planned but not built; both ArgoCD and the deploy Jenkinsfile point at `kustomize/base/`.
- **Single ArgoCD Application** — only `e-commerce` (dev) exists; the prod Application + cluster aren't wired up.
- **Cluster RBAC not managed in Terraform** — kubectl access relies on the agent's IAM identity being the cluster creator (implicit `system:masters`).
- **No persistence** for Prometheus / Loki / Grafana — `emptyDir` everywhere.
- **AlertManager email/SMTP** is still stubbed (commented out) — the three Slack receivers are live (webhook mounted from the `alertmanager-slack` Secret).
- **No NetworkPolicies, ResourceQuotas, or LimitRanges** on the app namespace.
- **Default credentials & public exposure** — Grafana ships with `admin` / `admin` (from the Helm values), and both Grafana and the ArgoCD server are internet-facing `LoadBalancer`s over plain HTTP (no TLS). Fine for a sandbox — source credentials from a Secret / Secrets Manager and front them with TLS before any real use.
- **Image tags are mutable** — centralized in [kustomize/base/kustomization.yml](kustomize/base/kustomization.yml) via the `images:` transformer and auto-bumped by `buildServicePipeline` (commit-back to `main` after each service build). Still not SHA-pinned, and ArgoCD Image Updater is not wired up (the pipeline's commit-back is what advances tags).

## 🎥 Demo

### 🔄 CI/CD — Jenkins

A `buildServicePipeline` run on agent `agent3` — *Build & Tag → Push → Update Manifest on Main*:

![Jenkins build pipeline](/images/jenkins_pipeline.png)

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

## AI failure agent (optional)

`vars/aiFailureAgent.groovy` runs from `post { failure }` of the `main`-branch pipelines (`Jenkinsfile`, `Jenkinsfile.argocd`, `Jenkinsfile.monitoring`, `Jenkinsfile.terraform.dev`). Choose the autonomy with the `AI_MODE` build parameter:

| `AI_MODE` | What happens on failure |
|-----------|-------------------------|
| `off` | Nothing |
| `diagnose` (default) | Claude reads the log, runs **read-only** `kubectl`/`aws eks describe` checks, prints a report |
| `propose` | + edits config (tfvars / kustomize / helm values only) and opens a **Pull Request**; never touches `main` |
| `approve` | + waits for a click in Jenkins (60 min), merges the PR, reruns the jobs |
| `auto` | Like `approve`, but skips the click when `resources/ai-agent/policy.sh` rates the change low-risk (tfvars only, node counts <= 3, `t3.medium`/`t3.large` only). Anything else still asks |

Guardrails: edits outside the allowlist are reverted; at most 20 changed lines; `AI_ATTEMPT` stops reruns after 2 attempts; the model cannot read Secrets or run write commands; build logs are redacted before they reach the model.

Setup on the agent: `INSTALL_CLAUDE_CLI=true ./jenkins/setup_jenkins_agent.sh` (installs the `claude` CLI; `jq` and `curl` are already installed), Bedrock access through the instance profile (`bedrock:InvokeModel*`), and the `github-person` credential (PAT with `repo` scope). Optional environment on the controller: `AI_ALLOWED_JOBS` (comma-separated job names the agent may rerun first, in order, e.g. the job that creates the cluster before the ArgoCD job; also `AI_JOB_HINTS`, free text telling the model what each job does), `CI_AI_MODEL` (Bedrock inference profile ID), `AI_KUBECONFIG` (a view-only kubeconfig for the agent's investigation).

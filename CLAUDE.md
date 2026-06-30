# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repository is

This is an **infrastructure / GitOps repository** — there is no application source code here. The application being deployed is Google's **Online Boutique** ("microservices-demo"): 11 services + Redis defined as plain Kubernetes manifests under [kustomize/base/](kustomize/base/). The images are pulled from public registries; this repo only provisions infrastructure, deploys manifests, and runs the CI/CD + observability stack.

The remote is an **internal GitHub Enterprise** instance (`github.dxc.com/knguyen308/E-Commerce.git`), not github.com — referenced in [argocd/application.yaml](argocd/application.yaml).

## Architecture & flow

The end-to-end pipeline is: **Terraform** provisions an EKS cluster → **Jenkins** deploys (kustomize) and builds the monitoring stack → **ArgoCD** continuously syncs the app manifests from Git → **Prometheus/Grafana/Loki** observe it. Each layer lives in its own top-level directory and is driven by a dedicated `Jenkinsfile.*`.

- **[terraform/](terraform/)** — One root module (VPC, subnets, IGW, EKS cluster + managed node group, IAM roles in [role.tf](terraform/role.tf), security groups in [sg.tf](terraform/sg.tf)). Multi-environment is done via tfvars/backend files in [terraform/environments/](terraform/environments/), **not** separate dirs or workspaces. The S3 backend block in [backend.tf](terraform/backend.tf) is empty and configured at `init` time via `-backend-config=environments/<env>-backend.hcl`. State locking uses S3 native conditional writes (`use_lockfile = true`, Terraform >= 1.10) — no DynamoDB table required. [main.tf](terraform/main.tf) contains a `null_resource.cleanup_eks_residual` with a destroy-time provisioner that tears down ENIs/ELBs/SGs left behind by EKS — important for `destroy` to succeed; respect the documented destroy order (Node Group → Cluster → cleanup → Subnet/IGW → VPC). The cleanup uses the AWS CLI and assumes the Jenkins agent is authenticated.

- **[kustomize/](kustomize/)** — Only `base/` currently exists. Each service has its own `*.yml` (Deployment + Service), wired together in [kustomize/base/kustomization.yml](kustomize/base/kustomization.yml). Image tags are hardcoded (`khoi2010/<svc>:2`) — no kustomize `images:` transformer or image-updater bumping. **Note:** the README *previously* described `kustomize/overlays/dev` and `kustomize/overlays/prod` with per-env replicas, but those overlays do not exist; the README has been corrected to flag this as a roadmap item. The Jenkinsfile and ArgoCD app both target `kustomize/base/` and namespace `webapps-dev`.

- **[argocd/application.yaml](argocd/application.yaml)** — A single ArgoCD `Application` (`e-commerce`) syncing `kustomize/base` → `webapps-dev` with automated prune + selfHeal and `CreateNamespace=true`. `repoURL` points at the internal GitHub Enterprise (`github.dxc.com/knguyen308/E-Commerce.git`); the repo credential is provisioned by `Jenkinsfile.argocd` from the `github-dxc` Jenkins credential.

- **[monitoring/](monitoring/)** — Installed by [monitoring/deploy.sh](monitoring/deploy.sh) (Helm) or `Jenkinsfile.monitoring`. `helm-values/` holds chart values for `kube-prometheus-stack`, `loki-stack`, and `prometheus-blackbox-exporter`; `alerts/`, `dashboards/`, `service-monitors/` hold the webapps-dev-specific PrometheusRules, Grafana dashboard ConfigMaps (labelled `grafana_dashboard=1` for the sidecar), and ServiceMonitors applied on top. The monitoring stack itself lands in the `monitoring` namespace; scrape configs and alerts target the `webapps-dev` namespace consistently.

- **[config/dev/](config/dev/)** — One-time RBAC bootstrap (namespace `webapps-dev`, ServiceAccount `jenkins`, namespaced `Role`/`RoleBinding`, long-lived token `Secret`) plus a `cluster-admin` `ClusterRoleBinding` for the Jenkins SA. See [config/dev/setup.sh](config/dev/setup.sh). The script applies `role.yml` twice (harmless dup) and the `cluster-admin` binding makes the scoped `app-role` in [role.yml](config/dev/role.yml) effectively unused — fixing this is on the roadmap.

- **[jenkins/](jenkins/)** — Custom Jenkins controller image ([Dockerfile](jenkins/Dockerfile), [plugins.txt](jenkins/plugins.txt)) and agent provisioning ([setup_jenkins_agent.sh](jenkins/setup_jenkins_agent.sh)). The controller is also runnable locally via [docker-compose.jenkins.yml](docker-compose.jenkins.yml).

## CI/CD: the Jenkinsfiles

There is no single build entrypoint — work is split across parameterized Jenkins pipeline jobs, all running on agent label `agent3`:

| File | Purpose | Key parameters |
|------|---------|----------------|
| [Jenkinsfile](Jenkinsfile) | Deploy app to EKS dev (`kubectl apply -k kustomize/base/` then `sleep 20 && kubectl get svc`). No build/push step. | — |
| [Jenkinsfile.terraform](Jenkinsfile.terraform) | Env-agnostic provision/destroy. Reads `terraform.tfvars` if present, does **not** wire up a backend config. | `TF_ACTION` (apply/destroy), `TF_DIR`, `AUTO_APPROVE`, `CHECK_TF_FMT` |
| [Jenkinsfile.terraform.dev](Jenkinsfile.terraform.dev), [Jenkinsfile.terraform.prod](Jenkinsfile.terraform.prod) | Same shape as `Jenkinsfile.terraform` but auto-pass `environments/<env>-backend.hcl` and `environments/<env>.tfvars`. | Same four params |
| [Jenkinsfile.argocd](Jenkinsfile.argocd) | Install/uninstall ArgoCD; on install also patches `argocd-server` to `LoadBalancer`, creates `webapps-dev` namespace, registers `github-dxc` repo credential, applies `argocd/application.yaml`. | `ACTION` (install/uninstall) |
| [Jenkinsfile.monitoring](Jenkinsfile.monitoring) | Install/uninstall Helm releases + apply alerts/monitors/dashboards. | `ACTION` (install/uninstall) |

All pipelines run on agent label `agent3` and now use **`aws eks update-kubeconfig`** at the start of each run instead of the `withKubeCredentials` plugin — the EKS API server URL is no longer hardcoded. The agent needs an AWS identity (instance profile or shared credentials) that can `eks:DescribeCluster` and `sts:GetCallerIdentity`. Cluster name and region are parameters (`CLUSTER_NAME`, `AWS_REGION`, defaulting to `shoppingapp-dev` / `ap-southeast-1`) so the same pipeline can target prod by overriding params at build time.

Terraform pipelines gate `apply`/`destroy` behind a manual `input` approval unless `AUTO_APPROVE=true`, and only enforce `terraform fmt -check` when `CHECK_TF_FMT=true`.

## Common commands

Terraform (run inside `terraform/`, backend + vars are env-specific):

```bash
terraform init -input=false -backend-config=environments/dev-backend.hcl
terraform plan  -var-file=environments/dev.tfvars
terraform apply -var-file=environments/dev.tfvars
terraform fmt -check -recursive   # CI formatting gate
terraform validate
```

Cluster access (two clusters, one context each):

```bash
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-dev  --alias dev
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-prod --alias prod
kubectl get pods -n webapps-dev --context=dev
```

Deploy app manually (what the Jenkinsfile does):

```bash
kubectl apply -k kustomize/base/
```

Monitoring (Helm-based, install is idempotent):

```bash
./monitoring/deploy.sh            # install
./monitoring/deploy.sh uninstall  # tear down (also: remove | delete)
```

## Conventions & gotchas

- **Region is `ap-southeast-1`** and cluster names are `shoppingapp-dev` / `shoppingapp-prod` throughout — keep these consistent across terraform vars, Jenkinsfiles, and kubeconfig commands.
- **App namespace is `webapps-dev`** throughout the repo — Jenkinsfile, ArgoCD app, RBAC, and the monitoring stack (`additionalScrapeConfigs`, alerts, ServiceMonitors, blackbox probes) all target it consistently. If you rename or add another env, sweep the whole repo.
- When the README and the actual manifests disagree (overlays, multiple ArgoCD apps, prod environment), **the manifests are ground truth**. The README has a "Known Gaps / Roadmap" section that calls out what's aspirational; trust that section over the rest of the README.
- Image tags in [kustomize/base/](kustomize/base/) are centralized in [kustomize/base/kustomization.yml](kustomize/base/kustomization.yml) via the `images:` transformer — **bump tags there, not in the per-service Deployment YAMLs** (the transformer overrides whatever is in the Deployment). Still mutable tags (no SHA digest), no ArgoCD Image Updater wired up; version changes remain a manual edit + commit.
- Shell scripts are Bash with `set -euo pipefail`; the destroy-time AWS cleanup in `main.tf` relies on the AWS CLI being available and authenticated on the Jenkins agent.
- Two clusters are documented, but only `shoppingapp-dev` is wired end-to-end (one ArgoCD App, one set of RBAC manifests, one namespace). Prod is provisioned by the Terraform pipeline but has no ArgoCD app, no RBAC bootstrap, and no monitoring deployment of its own.

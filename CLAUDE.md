# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repository is

This is primarily an **infrastructure / GitOps repository**. The application being deployed is Google's **Online Boutique** ("microservices-demo"): 11 services + Redis defined as plain Kubernetes manifests under [kustomize/base/](kustomize/base/). On the **`main` branch there is no application source** — only infra, manifests, and the CI/CD + observability stack.

**The app source does live in this repo, but on per-service branches**, not on `main`. Each service has its own long-lived branch (`frontend`, `adservice`, `cartservice`, `checkoutservice`, `currencyservice`, `emailservice`, `loadgenerator`, `paymentservice`, `productcatalogservice`, `recommendationservice`, `shippingservice`; plus a remote-only `shoppingassistantservice`) carrying that one service's source + `Dockerfile` and a thin `Jenkinsfile` that calls the shared library (see below). Images are built from those branches and published to Docker Hub (`khoi2010/<svc>`).

The remote is **github.com** (`github.com/kkhoi/E-Commerce.git`; the old internal GitHub Enterprise `github.dxc.com` is no longer used) — referenced in [argocd/application.yaml](argocd/application.yaml).

## Architecture & flow

The end-to-end pipeline is: **Terraform** provisions an EKS cluster → per-service branch pushes **build + push images** (via the `buildServicePipeline` shared library) and auto-bump the tag in `kustomization.yml` on `main` → **Jenkins** deploys the app and builds the monitoring stack → **ArgoCD** continuously syncs the app manifests from Git → **Prometheus/Grafana/Loki** observe it. Each infra layer lives in its own top-level directory and is driven by a dedicated `Jenkinsfile.*`.

- **[terraform/](terraform/)** — One root module (VPC, subnets, IGW, EKS cluster + managed node group, IAM roles in [role.tf](terraform/role.tf), security groups in [sg.tf](terraform/sg.tf)). Multi-environment is done via tfvars/backend files in [terraform/environments/](terraform/environments/), **not** separate dirs or workspaces — `dev`, `prod`, and `build` (see below). The S3 backend block in [backend.tf](terraform/backend.tf) is empty and configured at `init` time via `-backend-config=environments/<env>-backend.hcl`. State locking uses S3 native conditional writes (`use_lockfile = true`, Terraform >= 1.10) — no DynamoDB table required. [main.tf](terraform/main.tf) contains a `null_resource.cleanup_eks_residual` with a destroy-time provisioner that tears down ENIs/ELBs/SGs left behind by EKS — important for `destroy` to succeed; respect the documented destroy order (Node Group → Cluster → cleanup → Subnet/IGW → VPC). The cleanup uses the AWS CLI and assumes the Jenkins agent is authenticated. Two variables are opt-in per environment: `capacity_type` (`ON_DEMAND` by default) and `enable_cluster_autoscaler` (`false` by default; when `true` it also creates an OIDC provider + an IRSA role for Cluster Autoscaler and tags the node group's ASG for autodiscovery) — `dev`/`prod` don't set either, so they're structurally unaffected.


- **[kustomize/](kustomize/)** — Only `base/` currently exists. Each service has its own `*.yml` (Deployment + Service), wired together in [kustomize/base/kustomization.yml](kustomize/base/kustomization.yml). Image tags are set via the kustomize **`images:` transformer** in `kustomization.yml` (not in the per-service Deployment YAMLs), one entry per service — tags vary (`khoi2010/adservice:6`, `frontend:8`, `cartservice:5`, most others `:2`/`:3`, `redis:alpine`) and are bumped automatically by `buildServicePipeline` (see `vars/`). **Note:** the README *previously* described `kustomize/overlays/dev` and `kustomize/overlays/prod` with per-env replicas, but those overlays do not exist; the README has been corrected to flag this as a roadmap item. The Jenkinsfile and ArgoCD app both target `kustomize/base/` and namespace `webapps-dev`.

- **[vars/buildServicePipeline.groovy](vars/buildServicePipeline.groovy)** — A **Jenkins Shared Library** entrypoint (global library name `e-commerce-shared`, default version `main`). Service branches invoke it with a minimal wrapper (`@Library('e-commerce-shared@main') _` then `buildServicePipeline(serviceName: 'frontend', buildContext: 'frontend/.')`). Like the other pipelines it runs on the `agent3` Jenkins agent (`agent { label agentLabel }`, default `agent3`). It builds & pushes `khoi2010/<svc>:${BUILD_NUMBER}` + `:latest` with the agent's **Docker** daemon (`docker login` from the `docker-cred` credential, `docker build`, `docker push`, then removes the local images), so the agent needs Docker and the `jenkins` user in the `docker` group (see [jenkins/setup_jenkins_agent.sh](jenkins/setup_jenkins_agent.sh)). It then clones `main`, uses `awk` to rewrite the service's `newTag` in [kustomize/base/kustomization.yml](kustomize/base/kustomization.yml), and commits `chore(<svc>): update image to N [skip ci]` back to `main` (with rebase-retry). Those commits in the git log come from this library — ArgoCD then syncs the bumped manifest. Defaults are overridable via the `config` map (image name, agent label, credential IDs, git repo, retry count).

- **[argocd/application.yaml](argocd/application.yaml)** — A single ArgoCD `Application` (`e-commerce`) syncing `kustomize/base` → `webapps-dev` with automated prune + selfHeal and `CreateNamespace=true`. `repoURL` points at `github.com/kkhoi/E-Commerce.git`; the repo credential is provisioned by `Jenkinsfile.argocd` from the `github-person` Jenkins credential.

- **[monitoring/](monitoring/)** — Installed by [monitoring/deploy.sh](monitoring/deploy.sh) (Helm) or `Jenkinsfile.monitoring`. `helm-values/` holds chart values for `kube-prometheus-stack`, `loki-stack`, and `prometheus-blackbox-exporter`; `alerts/`, `dashboards/`, `service-monitors/` hold the webapps-dev-specific PrometheusRules, Grafana dashboard ConfigMaps (labelled `grafana_dashboard=1` for the sidecar), and ServiceMonitors applied on top. The monitoring stack itself lands in the `monitoring` namespace; scrape configs and alerts target the `webapps-dev` namespace consistently. **AlertManager posts to Slack** via three receivers (default/critical/webapps); the webhook URL is mounted from a Secret named `alertmanager-slack` (`slack_api_url_file`), so that Secret **must be created in the `monitoring` namespace before deploying** or AlertManager won't start. Email/SMTP is scaffolded in `global` but commented out.

- **[jenkins/](jenkins/)** — Custom Jenkins controller image ([Dockerfile](jenkins/Dockerfile), [plugins.txt](jenkins/plugins.txt)) and agent provisioning ([setup_jenkins_agent.sh](jenkins/setup_jenkins_agent.sh)). The controller is also runnable locally via [local/docker-compose.jenkins.yml](local/docker-compose.jenkins.yml). **The real production controller runs on its own EC2, separate from `agent3` and outside this repo** — `plugins.txt` (now includes the `kubernetes` plugin) only governs the containerized/local controller path, so the Kubernetes plugin and the `shoppingapp-build` Cloud connection must also be set up by hand on the real controller; [jenkins/casc/kubernetes-cloud.yaml.example](jenkins/casc/kubernetes-cloud.yaml.example) documents the fields to fill in (values are printed by `ci-build-cluster/bootstrap.sh`). — `plugins.txt` only governs the containerized/local controller path.

## CI/CD: the Jenkinsfiles

Work is split across parameterized Jenkins pipeline jobs (on `main`) running on agent label `agent3`, plus one shared-library build pipeline (invoked from service branches) that also runs on `agent3` by default:

| File | Purpose | Key parameters |
|------|---------|----------------|
| [vars/buildServicePipeline.groovy](vars/buildServicePipeline.groovy) | **Build + push** entrypoint (shared library, run from a service branch's thin `Jenkinsfile`). Runs on the `agent3` agent (label overridable via `agentLabel`); builds/pushes `khoi2010/<svc>:${BUILD_NUMBER}`+`:latest` to Docker Hub with Docker, then bumps that service's `newTag` in `kustomization.yml` and commits to `main`. | `serviceName`, `buildContext` (+ optional overrides in the `config` map) |
| [Jenkinsfile](Jenkinsfile) | Deploy app to EKS dev: `update-kubeconfig` → create namespace → `kubectl apply -k kustomize/base/` → wait on `kubectl rollout status deployment/frontend --timeout=120s` (dumps pod/deploy diagnostics + fails on timeout) → `kubectl get svc`. No build/push step. | `CLUSTER_NAME`, `AWS_REGION`, `NAMESPACE` |
| [Jenkinsfile.terraform](Jenkinsfile.terraform) | Env-agnostic provision/destroy. Reads `terraform.tfvars` if present, does **not** wire up a backend config. | `TF_ACTION` (apply/destroy), `TF_DIR`, `AUTO_APPROVE`, `CHECK_TF_FMT` |
| [Jenkinsfile.terraform.dev](Jenkinsfile.terraform.dev), [Jenkinsfile.terraform.prod](Jenkinsfile.terraform.prod) | Same shape as `Jenkinsfile.terraform` but auto-pass `environments/<env>-backend.hcl` and `environments/<env>.tfvars`. | Same four params |
| [Jenkinsfile.argocd](Jenkinsfile.argocd) | Install/uninstall ArgoCD; on install also patches `argocd-server` to `LoadBalancer`, creates `webapps-dev` namespace, registers `github-person` repo credential, applies `argocd/application.yaml`. | `ACTION` (install/uninstall) |
| [Jenkinsfile.monitoring](Jenkinsfile.monitoring) | Install/uninstall Helm releases + apply alerts/monitors/dashboards. | `ACTION` (install/uninstall) |

The `main`-branch pipelines (everything in the table above except `buildServicePipeline.groovy`) use **`aws eks update-kubeconfig`** at the start of each run instead of the `withKubeCredentials` plugin — the EKS API server URL is no longer hardcoded. The `agent3` EC2 instance has an **attached IAM role (instance profile)** — no static keys — that can `eks:DescribeCluster` and `sts:GetCallerIdentity`. Cluster name and region are parameters (`CLUSTER_NAME`, `AWS_REGION`, defaulting to `shoppingapp-dev` / `ap-southeast-1`) so the same pipeline can target prod by overriding params at build time. **Auth is purely IAM** — there is no ServiceAccount token or `kubeconfig` credential anywhere (the old `config/dev` SA bootstrap was removed). Kubernetes RBAC is **not** managed in Terraform (no `aws-auth`/EKS Access Entry), so kubectl access relies on the agent's IAM identity being the cluster creator (implicit `system:masters`).

`buildServicePipeline.groovy` uses the same `agent3` instance-profile model for AWS access but does not talk to any cluster: it only needs Docker Hub (`docker-cred`) and Git push access to `main` (`github-person`, which now holds a github.com PAT).

There is also a **disabled GitHub Actions workflow** at [.github/workflows/main.yml.bk](.github/workflows/main.yml.bk) (note the `.bk` suffix — inactive). It's an alternative image-build path: a matrix job over the service branches building/pushing to a *single* repo tagged per branch (`khoi2010/ecommerce-app:<branch>`) on a self-hosted runner. The live build path is the Jenkins shared library above, which uses per-service Docker Hub repos (`khoi2010/<svc>`) — don't confuse the two image-naming schemes.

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

Cluster access (one context each):

```bash
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-dev   --alias dev
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-prod  --alias prod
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
- Image tags in [kustomize/base/](kustomize/base/) are centralized in [kustomize/base/kustomization.yml](kustomize/base/kustomization.yml) via the `images:` transformer — **bump tags there, not in the per-service Deployment YAMLs** (the transformer overrides whatever is in the Deployment). In normal flow you don't hand-edit them: `buildServicePipeline` rewrites the relevant `newTag` and commits to `main` after a successful push, so a manual edit races with the next build's auto-bump. Tags are still mutable (no SHA digest) and there's no ArgoCD Image Updater — the commit-back from the build library is the "image updater."
- **The app source is on per-service branches, not `main`.** To change a service's code, work on that service's branch (e.g. `frontend`); its `Jenkinsfile` is just a `buildServicePipeline(...)` wrapper. Don't add service source to `main` — `main` is infra/GitOps + the shared library only. A change that spans code + manifests touches two branches.
- Shell scripts are Bash with `set -euo pipefail`; the destroy-time AWS cleanup in `main.tf` relies on the AWS CLI being available and authenticated on the Jenkins agent.
- Two clusters are provisioned by the same terraform root module, but they're not equivalent: `shoppingapp-dev` is wired end-to-end (one ArgoCD App, one set of RBAC manifests, one namespace); `shoppingapp-prod` is provisioned by the Terraform pipeline but has no ArgoCD app, no RBAC bootstrap, and no monitoring deployment of its own; `shoppingapp-build` runs no application at all — it exists solely to host Jenkins Kubernetes-pod build agents (see `buildServicePipeline.groovy` above) and has no ArgoCD/monitoring integration by design.
- **[vars/aiFailureAgent.groovy](vars/aiFailureAgent.groovy)** (+ scripts in [resources/ai-agent/](resources/ai-agent/)) — shared-library step called from `post { failure }` of the `main`-branch Jenkinsfiles. `AI_MODE` param: `diagnose` (read-only report) → `propose` (opens a fix PR) → `approve` (human click, merge, rerun) → `auto` (merges low-risk tfvars node-size changes without a click, per `policy.sh`). Never pushes to `main` directly; see the README section "AI failure agent".

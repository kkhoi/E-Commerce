# E-commerce Microservices on AWS EKS

This personal project demonstrates how to deploy a microservices-based e-commerce application on AWS using modern DevOps practices.

## 🚀 Tech Stack

- **Infrastructure**: AWS EKS, Terraform
- **CI/CD**: Jenkins, GitHub
- **Containerization**: Docker, Kubernetes
- **Monitoring**: Prometheus, Grafana, Blackbox Exporter
- **Logging**: Loki, Promtail
- **Alerting**: Alertmanager (email/slack notifications)

## 🔧 Setup & Installation

It should be have docker, awscli, kubectl, eksctl

Provision EKS Cluster using Terraform:

```bash
cd terraform

cp terraform.tfvars.example terraform.tfvars

cp backend.hcl.example backend.hcl

# Edit terraform.tfvars (region, ssh cidr, node size, key pair...)

# Edit backend.hcl (bucket, key, region, dynamodb_table)

# Create S3 bucket for remote state (replace bucket name and region)
aws s3api create-bucket --bucket shoppingapp-terraform-state --region ap-southeast-1 --create-bucket-configuration LocationConstraint=ap-southeast-1

# Enable versioning for state recovery
aws s3api put-bucket-versioning --bucket shoppingapp-terraform-state --versioning-configuration Status=Enabled

# Create DynamoDB table for state locking
aws dynamodb create-table --table-name shoppingapp-terraform-lock --attribute-definitions AttributeName=LockID,AttributeType=S --key-schema AttributeName=LockID,KeyType=HASH --billing-mode PAY_PER_REQUEST --region ap-southeast-1

terraform init -backend-config=backend.hcl -migrate-state

terraform plan

terraform apply

aws eks --region <region> update-kubeconfig --name <cluster_name>
```

create namespace, service account, role & assign role and create a secret for service account

Setup Jenkins to connect with GitHub repo, Dockerhub, EKS cluster

Run Jenkins pipeline to build, push image & deploy to EKS

## 📊 Monitoring & Alerting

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


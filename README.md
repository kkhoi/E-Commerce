# E-commerce Microservices on AWS EKS

This personal project demonstrates how to deploy a microservices-based e-commerce application on AWS using modern DevOps practices.

## 🚀 Tech Stack

- **Infrastructure**: AWS EKS, Terraform
- **CI/CD**: Jenkins, GitHub
- **Containerization**: Docker, Kubernetes
- **Monitoring**: Prometheus, Grafana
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
Install Prometheus, Grafana, Alertmanager and blackbox probe into `monitoring` namespace:

```bash
chmod +x monitoring/install-monitoring.sh
./monitoring/install-monitoring.sh
```

Access Grafana locally:

```bash
kubectl get svc -n monitoring monitoring-stack-grafana -w
```

When `EXTERNAL-IP` is assigned, open Grafana from browser:

```text
http://<EXTERNAL-IP>
```

Use port-forward only for Prometheus:

```bash
kubectl port-forward -n monitoring svc/monitoring-stack-kube-prom-prometheus 9090:9090
```

Get Grafana admin password:

```bash
kubectl get secret -n monitoring monitoring-stack-grafana -o jsonpath='{.data.admin-password}' | base64 -d && echo
```

Open dashboards:
- `http://<EXTERNAL-IP>` (Grafana via ELB)
- `http://localhost:9090` (Prometheus via port-forward)

## 📄 Logging

##🎥 Demo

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


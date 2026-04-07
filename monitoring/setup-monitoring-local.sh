#!/usr/bin/env bash
set -euo pipefail

# Best-practice local bootstrap:
# 1) Configure kubeconfig for target cluster
# 2) Setup EBS CSI + IRSA (cluster-level, one-time)
# 3) Install/upgrade monitoring stack in monitoring namespace

CLUSTER_NAME="${CLUSTER_NAME:-shoppingapp}"
AWS_REGION="${AWS_REGION:-ap-southeast-1}"

echo "[1/3] Configure kubeconfig"
aws eks update-kubeconfig --region "${AWS_REGION}" --name "${CLUSTER_NAME}"

echo "[2/3] Setup EBS CSI standard (one-time safe)"
CLUSTER_NAME="${CLUSTER_NAME}" AWS_REGION="${AWS_REGION}" ./monitoring/setup-ebs-csi-standard.sh

echo "[3/3] Install monitoring stack"
./monitoring/install-monitoring.sh

echo "Done. Verify resources:"
echo "kubectl get pods -n monitoring"
echo "kubectl get pvc -n monitoring"
echo "kubectl get svc -n monitoring"

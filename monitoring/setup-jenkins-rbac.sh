#!/bin/bash
# PREREQUISITE: Apply Jenkins RBAC to allow Jenkins to manage monitoring namespace
# Run this command ONCE from your local machine with admin access to EKS cluster
# This gives Jenkins service account (in webapps namespace) cluster-wide permissions

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RBAC_FILE="${SCRIPT_DIR}/jenkins-rbac.yaml"

CLUSTER_NAME="shoppingapp"
REGION="ap-southeast-1"

echo "Prerequisites:"
echo "  - kubectl configured for EKS cluster"
echo "  - Admin permissions on cluster"
echo ""

echo "Step 1: Update KUBECONFIG for EKS cluster"
aws eks --region ${REGION} update-kubeconfig --name ${CLUSTER_NAME}

echo "Step 2: Apply Jenkins RBAC"
test -f "${RBAC_FILE}"
kubectl apply -f "${RBAC_FILE}"

echo "Step 3: Verify ClusterRoleBinding"
kubectl get clusterrolebinding jenkins-monitoring-binding

echo "✓ Jenkins RBAC setup complete"
echo ""
echo "Now you can run Jenkins pipeline with Build Parameters."
echo "Or run manually: kubectl port-forward -n monitoring svc/monitoring-stack-grafana 3000:80"

#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

NAMESPACE="monitoring"
STACK_RELEASE="monitoring-stack"
BLACKBOX_RELEASE="blackbox-exporter"

echo "[1/7] Add Helm repos"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

echo "[2/7] Create namespace (skip if exists)"
kubectl get ns ${NAMESPACE} >/dev/null 2>&1 || kubectl create namespace ${NAMESPACE}

echo "[3/7] Install/upgrade kube-prometheus-stack"
helm upgrade --install ${STACK_RELEASE} prometheus-community/kube-prometheus-stack \
  --namespace ${NAMESPACE} \
  -f "${SCRIPT_DIR}/kube-prometheus-values.yaml"

echo "[4/7] Install/upgrade blackbox exporter"
helm upgrade --install ${BLACKBOX_RELEASE} prometheus-community/prometheus-blackbox-exporter \
  --namespace ${NAMESPACE} \
  -f "${SCRIPT_DIR}/blackbox-values.yaml"

echo "[5/8] Wait for Probe CRD"
kubectl wait --for=condition=Established crd/probes.monitoring.coreos.com --timeout=120s

echo "[6/8] Apply webapps probe"
kubectl apply -f "${SCRIPT_DIR}/webapps-blackbox-probe.yaml"

echo "[7/8] Wait for pods ready"
kubectl wait --for=condition=Ready pods --all -n ${NAMESPACE} --timeout=600s

echo "[8/8] Show access commands"
echo "Grafana admin user: admin"
echo "Grafana admin password:"
kubectl get secret -n ${NAMESPACE} ${STACK_RELEASE}-grafana -o jsonpath='{.data.admin-password}' | base64 -d && echo

echo "Port-forward Grafana"
echo "kubectl port-forward -n ${NAMESPACE} svc/${STACK_RELEASE}-grafana 3000:80"

echo "Port-forward Prometheus"
echo "kubectl port-forward -n ${NAMESPACE} svc/${STACK_RELEASE}-kube-prometheus-prometheus 9090:9090"

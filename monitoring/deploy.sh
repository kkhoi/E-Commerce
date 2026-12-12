#!/bin/bash
# =============================================================================
# Deploy Complete Monitoring Stack for Online Boutique on EKS
# =============================================================================
# Components:
#   1. kube-prometheus-stack (Prometheus + Grafana + AlertManager + kube-state-metrics + node-exporter)
#   2. Loki + Promtail (Log aggregation)
#   3. Tempo (Distributed tracing backend, OTLP)
#   4. Blackbox Exporter (Uptime/endpoint monitoring)
#   5. PrometheusRules (Alert rules for webapps-dev)
#   6. ServiceMonitors (Metrics scraping for webapps-dev)
#   7. Grafana Dashboards (Auto-loaded via ConfigMaps)
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMESPACE="monitoring"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info()  { echo -e "${BLUE}[INFO]${NC} $1"; }
log_ok()    { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# =============================================================================
# Pre-flight checks
# =============================================================================
preflight_checks() {
    log_info "Running pre-flight checks..."

    if ! command -v kubectl &> /dev/null; then
        log_error "kubectl not found. Please install kubectl first."
        exit 1
    fi

    if ! command -v helm &> /dev/null; then
        log_error "helm not found. Please install helm first."
        exit 1
    fi

    # Check cluster connectivity
    if ! kubectl cluster-info &> /dev/null; then
        log_error "Cannot connect to Kubernetes cluster. Check your kubeconfig."
        exit 1
    fi

    # Check webapps-dev namespace exists
    if ! kubectl get namespace webapps-dev &> /dev/null; then
        log_warn "Namespace 'webapps-dev' not found. Make sure your application is deployed."
    else
        log_ok "Namespace 'webapps-dev' exists"
        PODS=$(kubectl get pods -n webapps-dev --no-headers 2>/dev/null | wc -l)
        log_info "Found ${PODS} pods in webapps-dev namespace"
    fi

    log_ok "Pre-flight checks passed"
}

# =============================================================================
# Step 1: Create monitoring namespace
# =============================================================================
create_namespace() {
    log_info "Creating namespace '${NAMESPACE}'..."
    kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -
    log_ok "Namespace '${NAMESPACE}' ready"
}

# =============================================================================
# Step 2: Add Helm repositories
# =============================================================================
add_helm_repos() {
    log_info "Adding Helm repositories..."
    helm repo add prometheus-community https://prometheus-community.github.io/helm-charts 2>/dev/null || true
    helm repo add grafana https://grafana.github.io/helm-charts 2>/dev/null || true
    # Tempo chart moved to the grafana-community repo (maintained there since Jan 2026).
    helm repo add grafana-community https://grafana-community.github.io/helm-charts 2>/dev/null || true
    helm repo update
    log_ok "Helm repositories updated"
}

# =============================================================================
# Step 3: Install kube-prometheus-stack
# =============================================================================
install_prometheus_stack() {
    log_info "Installing kube-prometheus-stack (Prometheus + Grafana + AlertManager)..."

    helm upgrade --install kube-prometheus-stack \
        prometheus-community/kube-prometheus-stack \
        --namespace "${NAMESPACE}" \
        --values "${SCRIPT_DIR}/helm-values/kube-prometheus-stack-values.yaml" \
        --timeout 10m \
        --wait

    log_ok "kube-prometheus-stack installed"
}

# =============================================================================
# Step 4: Install Loki Stack (Logging)
# =============================================================================
install_loki_stack() {
    log_info "Installing Loki + Promtail (Log aggregation)..."

    helm upgrade --install loki-stack \
        grafana/loki-stack \
        --namespace "${NAMESPACE}" \
        --values "${SCRIPT_DIR}/helm-values/loki-stack-values.yaml" \
        --timeout 10m \
        --wait

    log_ok "Loki stack installed"
}

# =============================================================================
# Step 5: Install Tempo (Distributed tracing)
# =============================================================================
install_tempo() {
    log_info "Installing Tempo (Distributed tracing backend)..."

    helm upgrade --install tempo \
        grafana-community/tempo \
        --namespace "${NAMESPACE}" \
        --values "${SCRIPT_DIR}/helm-values/tempo-values.yaml" \
        --timeout 10m \
        --wait

    log_ok "Tempo installed (OTLP gRPC ingest on tempo.${NAMESPACE}.svc:4317)"
}

# =============================================================================
# Step 6: Install Blackbox Exporter (Uptime monitoring)
# =============================================================================
install_blackbox_exporter() {
    log_info "Installing Blackbox Exporter (Endpoint monitoring)..."

    helm upgrade --install blackbox-exporter \
        prometheus-community/prometheus-blackbox-exporter \
        --namespace "${NAMESPACE}" \
        --values "${SCRIPT_DIR}/helm-values/blackbox-exporter-values.yaml" \
        --timeout 5m \
        --wait

    log_ok "Blackbox Exporter installed"
}

# =============================================================================
# Step 7: Apply custom resources (alerts, monitors, dashboards)
# =============================================================================
apply_custom_resources() {
    log_info "Applying PrometheusRules (Alert rules)..."
    kubectl apply -f "${SCRIPT_DIR}/alerts/"
    log_ok "Alert rules applied"

    log_info "Applying ServiceMonitors..."
    kubectl apply -f "${SCRIPT_DIR}/service-monitors/"
    log_ok "ServiceMonitors applied"

    log_info "Applying Grafana dashboards..."
    kubectl apply -f "${SCRIPT_DIR}/dashboards/"
    log_ok "Grafana dashboards applied"
}

# =============================================================================
# Step 8: Verify installation
# =============================================================================
verify_installation() {
    log_info "Verifying installation..."
    echo ""

    log_info "=== Pods in ${NAMESPACE} namespace ==="
    kubectl get pods -n "${NAMESPACE}" -o wide
    echo ""

    log_info "=== Services in ${NAMESPACE} namespace ==="
    kubectl get svc -n "${NAMESPACE}"
    echo ""

    # Get Grafana URL
    GRAFANA_SVC=$(kubectl get svc -n "${NAMESPACE}" -l "app.kubernetes.io/name=grafana" -o jsonpath='{.items[0].status.loadBalancer.ingress[0].hostname}' 2>/dev/null || echo "")
    if [ -n "${GRAFANA_SVC}" ]; then
        log_ok "Grafana URL: http://${GRAFANA_SVC}"
    else
        GRAFANA_NODEPORT=$(kubectl get svc -n "${NAMESPACE}" -l "app.kubernetes.io/name=grafana" -o jsonpath='{.items[0].spec.ports[0].nodePort}' 2>/dev/null || echo "")
        if [ -n "${GRAFANA_NODEPORT}" ]; then
            log_ok "Grafana NodePort: ${GRAFANA_NODEPORT}"
        else
            log_info "Grafana service is being provisioned. Run: kubectl get svc -n ${NAMESPACE} -l app.kubernetes.io/name=grafana"
        fi
    fi

    echo ""
    log_info "=== Grafana Credentials ==="
    log_info "Username: admin"
    log_info "Password: admin (CHANGE THIS!)"
    echo ""
    log_info "=== PrometheusRules ==="
    kubectl get prometheusrules -n "${NAMESPACE}" 2>/dev/null || log_warn "PrometheusRules CRD not yet available"
    echo ""
    log_info "=== ServiceMonitors ==="
    kubectl get servicemonitors -n "${NAMESPACE}" 2>/dev/null || log_warn "ServiceMonitors CRD not yet available"
    echo ""
}

# =============================================================================
# Step 9: Print summary
# =============================================================================
print_summary() {
    echo ""
    echo "============================================================================="
    echo -e "${GREEN}  Monitoring Stack Deployment Complete!${NC}"
    echo "============================================================================="
    echo ""
    echo "  Components installed:"
    echo "  ✓ Prometheus         - Metrics collection & alerting engine"
    echo "  ✓ Grafana            - Dashboards & visualization"
    echo "  ✓ AlertManager       - Alert routing & notification"
    echo "  ✓ kube-state-metrics - Kubernetes object metrics"
    echo "  ✓ Node Exporter      - Node-level metrics (CPU/RAM/Disk)"
    echo "  ✓ Loki + Promtail    - Log aggregation from all pods"
    echo "  ✓ Tempo              - Distributed tracing (OTLP) + trace<->log correlation"
    echo "  ✓ Blackbox Exporter  - Endpoint uptime monitoring (HTTP/gRPC/TCP)"
    echo ""
    echo "  Custom resources:"
    echo "  ✓ PrometheusRules    - 15+ alert rules for webapps-dev namespace"
    echo "  ✓ ServiceMonitors    - Auto-scrape all webapps-dev services"
    echo "  ✓ Grafana Dashboards - Webapps Overview + Endpoint Status"
    echo ""
    echo "  Grafana datasources (auto-configured):"
    echo "  • Prometheus → Metrics & Alerts"
    echo "  • Loki       → Logs (query by namespace, pod, app; trace_id links to Tempo)"
    echo "  • Tempo      → Traces (per-request service map & span waterfall)"
    echo ""
    echo "  Next steps:"
    echo "  1. Access Grafana and change the admin password"
    echo "  2. Configure AlertManager receivers (Slack/Email) in:"
    echo "     ${SCRIPT_DIR}/helm-values/kube-prometheus-stack-values.yaml"
    echo "  3. Enable tracing on the app so Tempo receives spans. In each service"
    echo "     Deployment (kustomize/base/*) set:"
    echo "       ENABLE_TRACING=1"
    echo "       COLLECTOR_SERVICE_ADDR=tempo.${NAMESPACE}.svc.cluster.local:4317"
    echo "  4. Import additional dashboards from https://grafana.com/grafana/dashboards/"
    echo "     Recommended IDs: 15760 (K8s Overview), 13502 (Node Exporter)"
    echo ""
    echo "============================================================================="
}

# =============================================================================
# Main
# =============================================================================
main() {
    echo ""
    echo "============================================================================="
    echo "  Online Boutique - Monitoring Stack Deployment"
    echo "============================================================================="
    echo ""

    preflight_checks
    create_namespace
    add_helm_repos
    install_prometheus_stack
    install_loki_stack
    install_tempo
    install_blackbox_exporter
    apply_custom_resources
    verify_installation
    print_summary
}

# =============================================================================
# Uninstall function (run with: ./deploy.sh uninstall)
# =============================================================================
uninstall() {
    log_warn "Uninstalling monitoring stack..."
    echo ""

    helm uninstall blackbox-exporter -n "${NAMESPACE}" 2>/dev/null || true
    helm uninstall tempo -n "${NAMESPACE}" 2>/dev/null || true
    helm uninstall loki-stack -n "${NAMESPACE}" 2>/dev/null || true
    helm uninstall kube-prometheus-stack -n "${NAMESPACE}" 2>/dev/null || true

    kubectl delete -f "${SCRIPT_DIR}/alerts/" 2>/dev/null || true
    kubectl delete -f "${SCRIPT_DIR}/service-monitors/" 2>/dev/null || true
    kubectl delete -f "${SCRIPT_DIR}/dashboards/" 2>/dev/null || true

    # Clean up CRDs (optional - uncomment if needed)
    # kubectl delete crd prometheusrules.monitoring.coreos.com 2>/dev/null || true
    # kubectl delete crd servicemonitors.monitoring.coreos.com 2>/dev/null || true
    # kubectl delete crd podmonitors.monitoring.coreos.com 2>/dev/null || true
    # kubectl delete crd alertmanagerconfigs.monitoring.coreos.com 2>/dev/null || true

    log_ok "Monitoring stack uninstalled"
    log_info "Note: Namespace '${NAMESPACE}' and PVCs were preserved. Delete manually if needed:"
    log_info "  kubectl delete namespace ${NAMESPACE}"
}

# Parse arguments
case "${1:-}" in
    uninstall|remove|delete)
        uninstall
        ;;
    *)
        main
        ;;
esac

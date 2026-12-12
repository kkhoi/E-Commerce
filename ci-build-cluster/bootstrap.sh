#!/bin/bash
# =============================================================================
# Bootstrap the shoppingapp-build EKS cluster for Jenkins Kubernetes-pod
# builders (Kaniko image builds triggered by vars/buildServicePipeline.groovy).
#
# Prerequisites:
#   - terraform apply already run against terraform/environments/build.tfvars
#     (backend initialized with terraform/environments/build-backend.hcl), from
#     the terraform/ directory.
#   - kubectl, helm, aws CLI available and authenticated.
#
# What this does:
#   1. Points kubectl at shoppingapp-build.
#   2. Installs the Cluster Autoscaler (IRSA role from terraform output),
#      so the Spot node group scales 0 <-> N based on pending build pods.
#   3. Creates the `ci-build` namespace and a `jenkins-builder` ServiceAccount
#      the Jenkins Kubernetes plugin will authenticate as.
#   4. Prints the API server URL, CA cert, and a long-lived token to paste
#      into a Jenkins "Kubernetes" Cloud + credential on the controller
#      (the controller is a separate EC2, outside this repo, so this step
#      cannot be automated from here).
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TERRAFORM_DIR="${SCRIPT_DIR}/../terraform"

CLUSTER_NAME="${CLUSTER_NAME:-shoppingapp-build}"
AWS_REGION="${AWS_REGION:-ap-southeast-1}"
NAMESPACE="ci-build"
SERVICE_ACCOUNT="jenkins-builder"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()  { echo -e "${BLUE}[INFO]${NC} $1"; }
log_ok()    { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

preflight_checks() {
    log_info "Running pre-flight checks..."
    for bin in kubectl helm aws terraform; do
        if ! command -v "${bin}" &> /dev/null; then
            log_error "${bin} not found. Please install it first."
            exit 1
        fi
    done
    log_ok "Pre-flight checks passed"
}

configure_kubectl() {
    log_info "Pointing kubectl at ${CLUSTER_NAME}..."
    aws eks update-kubeconfig --name "${CLUSTER_NAME}" --region "${AWS_REGION}"
    kubectl cluster-info
    log_ok "kubectl configured for ${CLUSTER_NAME}"
}

install_cluster_autoscaler() {
    log_info "Reading cluster-autoscaler IAM role ARN from terraform output..."
    local role_arn
    role_arn="$(terraform -chdir="${TERRAFORM_DIR}" output -raw cluster_autoscaler_role_arn 2>/dev/null || true)"

    if [ -z "${role_arn}" ] || [ "${role_arn}" = "null" ]; then
        log_error "cluster_autoscaler_role_arn is empty. Did you run 'terraform apply' with" \
                   "environments/build.tfvars (enable_cluster_autoscaler = true) and the" \
                   "build backend initialized?"
        exit 1
    fi
    log_ok "cluster-autoscaler role: ${role_arn}"

    log_info "Installing Cluster Autoscaler..."
    helm repo add autoscaler https://kubernetes.github.io/autoscaler 2>/dev/null || true
    helm repo update autoscaler

    helm upgrade --install cluster-autoscaler autoscaler/cluster-autoscaler \
        --namespace kube-system \
        --set autoDiscovery.clusterName="${CLUSTER_NAME}" \
        --set awsRegion="${AWS_REGION}" \
        --set rbac.serviceAccount.name=cluster-autoscaler \
        --set "rbac.serviceAccount.annotations.eks\.amazonaws\.com/role-arn=${role_arn}" \
        --set extraArgs.balance-similar-node-groups=true \
        --set extraArgs.skip-nodes-with-system-pods=false \
        --set extraArgs.scale-down-unneeded-time=5m \
        --timeout 5m \
        --wait

    log_ok "Cluster Autoscaler installed (scales the Spot node group 0 <-> max based on pending pods)"
}

create_namespace_and_service_account() {
    log_info "Creating namespace '${NAMESPACE}'..."
    kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

    log_info "Creating ServiceAccount '${SERVICE_ACCOUNT}' + RBAC for the Jenkins Kubernetes plugin..."
    kubectl apply -f - <<EOF
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ${SERVICE_ACCOUNT}
  namespace: ${NAMESPACE}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: jenkins-builder
  namespace: ${NAMESPACE}
rules:
  - apiGroups: [""]
    resources: ["pods", "pods/log", "pods/exec", "events", "persistentvolumeclaims", "secrets", "configmaps"]
    verbs: ["get", "list", "watch", "create", "delete", "update"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: jenkins-builder
  namespace: ${NAMESPACE}
subjects:
  - kind: ServiceAccount
    name: ${SERVICE_ACCOUNT}
    namespace: ${NAMESPACE}
roleRef:
  kind: Role
  name: jenkins-builder
  apiGroup: rbac.authorization.k8s.io
---
apiVersion: v1
kind: Secret
metadata:
  name: ${SERVICE_ACCOUNT}-token
  namespace: ${NAMESPACE}
  annotations:
    kubernetes.io/service-account.name: ${SERVICE_ACCOUNT}
type: kubernetes.io/service-account-token
EOF

    log_ok "ServiceAccount + RBAC ready in namespace '${NAMESPACE}'"
}

print_jenkins_cloud_config() {
    log_info "Waiting for the ServiceAccount token to populate..."
    for i in $(seq 1 10); do
        TOKEN="$(kubectl get secret "${SERVICE_ACCOUNT}-token" -n "${NAMESPACE}" -o jsonpath='{.data.token}' 2>/dev/null | base64 -d || true)"
        [ -n "${TOKEN}" ] && break
        sleep 2
    done

    if [ -z "${TOKEN}" ]; then
        log_error "Token did not populate in time. Re-run: kubectl get secret ${SERVICE_ACCOUNT}-token -n ${NAMESPACE} -o jsonpath='{.data.token}' | base64 -d"
        exit 1
    fi

    API_URL="$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')"
    CA_CERT="$(kubectl get secret "${SERVICE_ACCOUNT}-token" -n "${NAMESPACE}" -o jsonpath='{.data.ca\.crt}')"

    echo ""
    echo "============================================================================="
    echo -e "${GREEN}  shoppingapp-build cluster ready${NC}"
    echo "============================================================================="
    echo ""
    echo "  On the Jenkins CONTROLLER (separate EC2, not managed by this repo):"
    echo "  1. Install the 'kubernetes' plugin (see jenkins/plugins.txt)."
    echo "  2. Manage Jenkins > Credentials: add a 'Secret text' credential with the"
    echo "     token below (or use jenkins/casc/kubernetes-cloud.yaml.example as a"
    echo "     starting point if you manage the controller via JCasC)."
    echo "  3. Manage Jenkins > Clouds > New cloud > Kubernetes:"
    echo "       Kubernetes URL:      ${API_URL}"
    echo "       Namespace:           ${NAMESPACE}"
    echo "       Credentials:         (the Secret text credential from step 2)"
    echo "       Disable https certificate check: only if you don't want to paste the CA below"
    echo ""
    echo "  Kubernetes API server CA cert (base64, paste into the credential's CA cert field if asked):"
    echo "  ${CA_CERT}"
    echo ""
    echo "  ServiceAccount token (Secret text credential value):"
    echo "  ${TOKEN}"
    echo ""
    echo "  vars/buildServicePipeline.groovy's inline pod template already targets"
    echo "  this Kubernetes Cloud once it's registered — no further pod template"
    echo "  config is needed on the controller."
    echo "============================================================================="
}

main() {
    echo ""
    echo "============================================================================="
    echo "  shoppingapp-build - CI build cluster bootstrap"
    echo "============================================================================="
    echo ""

    preflight_checks
    configure_kubectl
    install_cluster_autoscaler
    create_namespace_and_service_account
    print_jenkins_cloud_config
}

main

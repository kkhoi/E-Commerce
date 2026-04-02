#!/usr/bin/env bash
set -euo pipefail

# Standard EKS setup for persistent volumes with EBS CSI + IRSA
# Prereqs: aws cli, kubectl, eksctl, IAM permissions for EKS/IAM

CLUSTER_NAME="${CLUSTER_NAME:-shoppingapp}"
AWS_REGION="${AWS_REGION:-ap-southeast-1}"
ROLE_NAME="${ROLE_NAME:-AmazonEKS_EBS_CSI_DriverRole}"
SA_NAME="ebs-csi-controller-sa"
SA_NAMESPACE="kube-system"

echo "[1/9] Update kubeconfig"
aws eks update-kubeconfig --region "${AWS_REGION}" --name "${CLUSTER_NAME}"

echo "[2/9] Ensure OIDC provider"
eksctl utils associate-iam-oidc-provider --cluster "${CLUSTER_NAME}" --region "${AWS_REGION}" --approve

echo "[3/9] Create/Update IAM service account role"
eksctl create iamserviceaccount \
  --cluster "${CLUSTER_NAME}" \
  --region "${AWS_REGION}" \
  --namespace "${SA_NAMESPACE}" \
  --name "${SA_NAME}" \
  --attach-policy-arn arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy \
  --role-name "${ROLE_NAME}" \
  --override-existing-serviceaccounts \
  --approve

AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${ROLE_NAME}"

echo "[4/9] Ensure EBS CSI addon exists"
if aws eks describe-addon --cluster-name "${CLUSTER_NAME}" --addon-name aws-ebs-csi-driver --region "${AWS_REGION}" >/dev/null 2>&1; then
  CURRENT_STATUS="$(aws eks describe-addon --cluster-name "${CLUSTER_NAME}" --addon-name aws-ebs-csi-driver --region "${AWS_REGION}" --query 'addon.status' --output text)"
  echo "Addon exists with status: ${CURRENT_STATUS}"
else
  echo "Addon not found, creating..."
  aws eks create-addon \
    --cluster-name "${CLUSTER_NAME}" \
    --addon-name aws-ebs-csi-driver \
    --region "${AWS_REGION}" \
    --service-account-role-arn "${ROLE_ARN}" >/dev/null
fi

echo "[5/9] Wait addon to become ACTIVE"
READY="false"
for i in {1..30}; do
  STATUS="$(aws eks describe-addon --cluster-name "${CLUSTER_NAME}" --addon-name aws-ebs-csi-driver --region "${AWS_REGION}" --query 'addon.status' --output text 2>/dev/null || echo UNKNOWN)"
  echo "  addon status: ${STATUS}"
  if [ "${STATUS}" = "ACTIVE" ]; then
    READY="true"
    break
  fi
  sleep 10
done

if [ "${READY}" != "true" ]; then
  echo "ERROR: EBS CSI addon did not become ACTIVE in time" >&2
  exit 1
fi

echo "[6/9] Reconcile addon with IRSA role"
for i in {1..12}; do
  if aws eks update-addon \
      --cluster-name "${CLUSTER_NAME}" \
      --addon-name aws-ebs-csi-driver \
      --region "${AWS_REGION}" \
      --service-account-role-arn "${ROLE_ARN}" \
      --resolve-conflicts OVERWRITE >/dev/null 2>&1; then
    echo "  update-addon succeeded"
    break
  fi
  echo "  update-addon retry ${i}/12..."
  sleep 10
done

echo "[7/9] Verify IRSA annotation on service account"
kubectl get sa "${SA_NAME}" -n "${SA_NAMESPACE}" -o yaml | grep -i 'eks.amazonaws.com/role-arn' || {
  echo "ERROR: IRSA annotation missing on ${SA_NAMESPACE}/${SA_NAME}" >&2
  exit 1
}

echo "[8/9] Restart EBS CSI controller"
kubectl rollout restart deployment ebs-csi-controller -n kube-system
kubectl rollout status deployment ebs-csi-controller -n kube-system --timeout=300s

echo "[9/9] Show EBS CSI pods"
kubectl get pods -n kube-system | grep ebs || true

echo "[10/10] Next steps"
echo "Run monitoring install with persistent values:"
echo "  helm upgrade --install monitoring-stack prometheus-community/kube-prometheus-stack -n monitoring -f monitoring/kube-prometheus-values.yaml"
echo "If old PVCs are still pending, recreate them:"
echo "  kubectl delete pvc --all -n monitoring"

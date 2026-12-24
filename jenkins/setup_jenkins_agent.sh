#!/bin/bash
# Provision / upgrade a Jenkins *agent* (Ubuntu/Debian). Safe to re-run: each tool is
# only reinstalled when its version differs from the requested one.
#
# Override versions via environment, e.g.:
#   TERRAFORM_VERSION=1.11.0 KUBECTL_VERSION=1.34.1 ./setup_jenkins_agent.sh
# Empty KUBECTL_VERSION / HELM_VERSION / EKSCTL_VERSION means "latest release".
#
# The agent only needs Java + a `jenkins` user + the tools below; the controller
# itself runs from jenkins/Dockerfile and is NOT installed here.
#
# Optional volume: mount a disk (e.g. an EBS volume) at AGENT_WORKDIR *before* running
# the script, so workspaces and Docker layers don't fill the root disk.
set -euo pipefail

TERRAFORM_VERSION="${TERRAFORM_VERSION:-1.10.5}"
KUBECTL_VERSION="${KUBECTL_VERSION:-}"
HELM_VERSION="${HELM_VERSION:-}"
EKSCTL_VERSION="${EKSCTL_VERSION:-}"
INSTALL_CLAUDE_CLI="${INSTALL_CLAUDE_CLI:-false}"   # only for jenkins/ai-analyze.sh (currently disabled)
AGENT_WORKDIR="${AGENT_WORKDIR:-/var/jenkins_agent}"   # Remote root directory in the node config
DOCKER_DATA_ROOT="${DOCKER_DATA_ROOT:-}"              # e.g. /data/docker to keep images on a mounted volume

case "$(uname -m)" in
  x86_64)  ARCH=amd64;  AWS_ARCH=x86_64 ;;
  aarch64) ARCH=arm64;  AWS_ARCH=aarch64 ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac
export DEBIAN_FRONTEND=noninteractive
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

sudo apt-get update
sudo apt-get install -y fontconfig openjdk-21-jre ca-certificates curl unzip git jq docker.io
java -version

# jenkins user + workspace directory (owned by jenkins; mount a volume here if wanted)
id jenkins &>/dev/null || sudo useradd --system --create-home --shell /bin/bash jenkins
sudo install -d -o jenkins -g jenkins -m 0755 "${AGENT_WORKDIR}"

# Docker access via group membership instead of a world-writable socket.
# Takes effect on the next login / agent reconnect.
sudo usermod -aG docker jenkins
sudo usermod -aG docker "$USER"
sudo systemctl enable --now docker

if [ -n "${DOCKER_DATA_ROOT}" ]; then
  sudo install -d -m 0711 "${DOCKER_DATA_ROOT}"
  echo "{\"data-root\": \"${DOCKER_DATA_ROOT}\"}" | sudo tee /etc/docker/daemon.json > /dev/null
  sudo systemctl restart docker
fi

# AWS CLI v2 (the apt "awscli" package is v1 and is gone on Ubuntu 24.04); --update upgrades in place
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${AWS_ARCH}.zip" -o "${TMP}/awscliv2.zip"
unzip -oq "${TMP}/awscliv2.zip" -d "${TMP}"
sudo "${TMP}/aws/install" --update

# kubectl
KUBECTL_VERSION="${KUBECTL_VERSION:-$(curl -fsSL https://dl.k8s.io/release/stable.txt | sed 's/^v//')}"
if ! kubectl version --client 2>/dev/null | grep -q "v${KUBECTL_VERSION}"; then
  curl -fsSLo "${TMP}/kubectl" "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${ARCH}/kubectl"
  sudo install -o root -g root -m 0755 "${TMP}/kubectl" /usr/local/bin/kubectl
fi

# helm
if [ -z "${HELM_VERSION}" ] || ! helm version --short 2>/dev/null | grep -q "v${HELM_VERSION#v}"; then
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 \
    | DESIRED_VERSION="${HELM_VERSION:+v${HELM_VERSION#v}}" bash
fi

# eksctl
EKSCTL_URL="https://github.com/eksctl-io/eksctl/releases/latest/download"
[ -n "${EKSCTL_VERSION}" ] && EKSCTL_URL="https://github.com/eksctl-io/eksctl/releases/download/v${EKSCTL_VERSION#v}"
if [ -z "${EKSCTL_VERSION}" ] || ! eksctl version 2>/dev/null | grep -q "${EKSCTL_VERSION#v}"; then
  curl -fsSL "${EKSCTL_URL}/eksctl_$(uname -s)_${ARCH}.tar.gz" | tar -xz -C "${TMP}"
  sudo install -m 0755 "${TMP}/eksctl" /usr/local/bin/eksctl
fi

# terraform
if ! terraform version 2>/dev/null | head -1 | grep -q "v${TERRAFORM_VERSION}$"; then
  curl -fsSL "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_${ARCH}.zip" -o "${TMP}/terraform.zip"
  sudo unzip -o "${TMP}/terraform.zip" terraform -d /usr/local/bin/
fi

# Claude Code CLI (headless AI build-failure analysis, see jenkins/ai-analyze.sh)
if [ "${INSTALL_CLAUDE_CLI}" = "true" ]; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
  sudo apt-get install -y nodejs
  sudo npm install -g @anthropic-ai/claude-code
fi

echo "Installed versions:"
docker --version
aws --version
kubectl version --client
helm version --short
eksctl version
terraform version | head -1

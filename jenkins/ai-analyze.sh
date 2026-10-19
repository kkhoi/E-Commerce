#!/bin/bash
# Summarise a failed build's diagnostics, or review a terraform plan, with Claude.
# Read-only: the model gets the (redacted) text on stdin and no tools.
# Never fails the calling pipeline.
# Usage: ai-analyze.sh <file> [context-label] [failure|plan]
# Backend: AWS Bedrock (CLAUDE_CODE_USE_BEDROCK=1, auth via agent3's instance profile)
#          or the Anthropic API (ANTHROPIC_API_KEY). Bedrock is the default in the Jenkinsfiles.
# Requires: claude CLI, and CI_AI_MODEL set to a Bedrock inference profile ID when using Bedrock.
set -uo pipefail

DIAG_FILE="${1:-}"
LABEL="${2:-Jenkins build}"
MODE="${3:-failure}"
MODEL="${CI_AI_MODEL:-claude-sonnet-5-5}"
MAX_LINES="${CI_AI_MAX_LINES:-400}"

if ! command -v claude >/dev/null 2>&1; then
    echo "[ai-analyze] skipped: claude CLI not installed"
    exit 0
fi
if [[ "${CLAUDE_CODE_USE_BEDROCK:-}" == "1" ]]; then
    if [[ -z "${CI_AI_MODEL:-}" ]]; then
        echo "[ai-analyze] skipped: set CI_AI_MODEL to a Bedrock inference profile ID (see Jenkinsfile)"
        exit 0
    fi
elif [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
    echo "[ai-analyze] skipped: no backend configured (set CLAUDE_CODE_USE_BEDROCK=1 or ANTHROPIC_API_KEY)"
    exit 0
fi
if [[ ! -s "${DIAG_FILE}" ]]; then
    echo "[ai-analyze] skipped: no diagnostics file '${DIAG_FILE}'"
    exit 0
fi

# Trim and redact before anything leaves the agent.
redact() {
    sed -E \
        -e 's/(sk-ant-[A-Za-z0-9_-]+)/[REDACTED]/g' \
        -e 's#(hooks\.slack\.com/services/)[A-Za-z0-9/]+#\1[REDACTED]#g' \
        -e 's/(AKIA|ASIA)[A-Z0-9]{16}/[REDACTED]/g' \
        -e 's/((password|passwd|secret|token|api[_-]?key)["'"'"' :=]+)[^ "'"'"']+/\1[REDACTED]/Ig' \
        -e 's/(eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_.-]+)/[REDACTED]/g'
}

case "${MODE}" in
    plan)
        HEADER="===== AI plan review (${MODEL}) ====="
        PROMPT="You are an SRE reviewing a Terraform plan for the dev EKS cluster (Online Boutique).
Below is the terraform plan output: ${LABEL}. The approver will read this summary before clicking Approve.
Reply in Vietnamese, at most 12 lines, in this format:
1. Summary: number of resources to create / update / destroy, and the main resource types
2. Risks: destroy or replace of EKS cluster, node group, VPC, subnet, IAM role, security group, or changes that may cause downtime
3. Recommendation: approve, check further (say what to check), or stop
Base the answer only on the plan provided. If the plan has no changes, say so explicitly."
        ;;
    *)
        HEADER="===== AI analysis (${MODEL}) ====="
        PROMPT="You are an SRE supporting CI/CD for the Online Boutique app on EKS (Jenkins, Kustomize, ArgoCD).
Below is diagnostic information from a failed run: ${LABEL}.
Reply in Vietnamese, at most 12 lines, in this format:
1. Most likely root cause (with evidence quoted from the log)
2. How to check or fix it (specific commands if applicable)
3. Confidence (high / medium / low)
If the log is not enough to conclude, say what additional information is needed. Base the answer only on the data provided."
        ;;
esac

echo "${HEADER}"
tail -n "${MAX_LINES}" "${DIAG_FILE}" | redact \
    | timeout 120 claude -p "${PROMPT}" --model "${MODEL}" --tools "" --max-turns 1 \
    || echo "[ai-analyze] analysis failed (non-fatal)"
echo "=================================="
exit 0

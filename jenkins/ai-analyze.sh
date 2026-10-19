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
        PROMPT="Bạn là SRE review thay đổi hạ tầng Terraform cho cluster EKS dev (dự án Online Boutique).
Dưới đây là output của terraform plan: ${LABEL}. Người duyệt sẽ đọc phần tóm tắt này trước khi bấm approve.
Trả lời bằng tiếng Việt, tối đa 12 dòng, theo mẫu:
1. Tóm tắt: số resource tạo mới / sửa / xóa, và các loại resource chính
2. Rủi ro: xóa hoặc thay thế EKS cluster, node group, VPC, subnet, IAM role, security group, hoặc thay đổi có thể gây downtime
3. Khuyến nghị: nên approve, nên kiểm tra thêm (ghi rõ cần kiểm tra gì), hay nên dừng
Chỉ dựa vào plan được cung cấp. Nếu plan không có thay đổi nào, nói rõ điều đó."
        ;;
    *)
        HEADER="===== AI analysis (${MODEL}) ====="
        PROMPT="Bạn là SRE hỗ trợ CI/CD cho dự án Online Boutique trên EKS (Jenkins, Kustomize, ArgoCD).
Dưới đây là thông tin chẩn đoán của một lần chạy thất bại: ${LABEL}.
Trả lời bằng tiếng Việt, tối đa 12 dòng, theo mẫu:
1. Nguyên nhân khả dĩ nhất (kèm bằng chứng trích từ log)
2. Cách kiểm tra/khắc phục (lệnh cụ thể nếu có)
3. Mức độ tự tin (cao/trung bình/thấp)
Nếu log không đủ để kết luận, nói rõ cần thêm thông tin gì. Chỉ dựa vào dữ liệu được cung cấp."
        ;;
esac

echo "${HEADER}"
tail -n "${MAX_LINES}" "${DIAG_FILE}" | redact \
    | timeout 120 claude -p "${PROMPT}" --model "${MODEL}" --tools "" --max-turns 1 \
    || echo "[ai-analyze] analysis failed (non-fatal)"
echo "=================================="
exit 0

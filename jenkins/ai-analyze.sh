#!/bin/bash
# Summarise a failed build's diagnostics with Claude. Read-only: the model gets
# the (redacted) text on stdin and no tools. Never fails the calling pipeline.
# Usage: ai-analyze.sh <diag-file> [context-label]
# Requires: ANTHROPIC_API_KEY (Jenkins credential 'anthropic-api-key'), claude CLI.
set -uo pipefail

DIAG_FILE="${1:-}"
LABEL="${2:-Jenkins build}"
MODEL="${CI_AI_MODEL:-claude-sonnet-5-5}"
MAX_LINES="${CI_AI_MAX_LINES:-400}"

if [[ -z "${ANTHROPIC_API_KEY:-}" ]] || ! command -v claude >/dev/null 2>&1; then
    echo "[ai-analyze] skipped: ANTHROPIC_API_KEY or claude CLI not available"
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

PROMPT="Bạn là SRE hỗ trợ CI/CD cho dự án Online Boutique trên EKS (Jenkins, Kustomize, ArgoCD).
Dưới đây là thông tin chẩn đoán của một lần chạy thất bại: ${LABEL}.
Trả lời bằng tiếng Việt, tối đa 12 dòng, theo mẫu:
1. Nguyên nhân khả dĩ nhất (kèm bằng chứng trích từ log)
2. Cách kiểm tra/khắc phục (lệnh cụ thể nếu có)
3. Mức độ tự tin (cao/trung bình/thấp)
Nếu log không đủ để kết luận, nói rõ cần thêm thông tin gì. Chỉ dựa vào dữ liệu được cung cấp."

echo "===== AI analysis (${MODEL}) ====="
tail -n "${MAX_LINES}" "${DIAG_FILE}" | redact \
    | timeout 120 claude -p "${PROMPT}" --model "${MODEL}" --tools "" --max-turns 1 \
    || echo "[ai-analyze] analysis failed (non-fatal)"
echo "=================================="
exit 0

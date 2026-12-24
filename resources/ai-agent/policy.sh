#!/bin/bash
# AI failure agent, step 2: decide what to do with the edits the model made to the working tree.
# Always exits 0; the verdict is the first line of stdout:
#   RESULT=none       no changes
#   RESULT=forbidden  a file outside the allowlist was touched (caller must revert)
#   RESULT=human      allowed change, but needs a human to approve it
#   RESULT=auto       low-risk change that may be merged without a human (mode "auto" only)
# Followed by one line of explanation.
set -uo pipefail

ALLOWED_RE='^(terraform/environments/[^/]+\.tfvars|kustomize/base/[^/]+\.ya?ml|monitoring/helm-values/[^/]+\.ya?ml)$'
AUTO_FILE_RE='^terraform/environments/[^/]+\.tfvars$'
MAX_DIFF_LINES="${AI_MAX_DIFF_LINES:-20}"
MAX_NODES="${AI_MAX_NODES:-3}"

tracked="$(git diff --name-only)"
untracked="$(git ls-files --others --exclude-standard)"

if [[ -z "${tracked}" && -z "${untracked}" ]]; then echo "RESULT=none"; echo "no changes"; exit 0; fi
if [[ -n "${untracked}" ]]; then echo "RESULT=forbidden"; echo "new files are not allowed: ${untracked//$'\n'/, }"; exit 0; fi

while IFS= read -r f; do
    [[ "${f}" =~ ${ALLOWED_RE} ]] || { echo "RESULT=forbidden"; echo "file outside the allowlist: ${f}"; exit 0; }
done <<< "${tracked}"

changed="$(git diff --numstat | awk '{s+=$1+$2} END{print s+0}')"
if [[ "${changed}" -gt "${MAX_DIFF_LINES}" ]]; then
    echo "RESULT=human"; echo "diff is ${changed} lines (> ${MAX_DIFF_LINES})"; exit 0
fi

while IFS= read -r f; do
    [[ "${f}" =~ ${AUTO_FILE_RE} ]] || { echo "RESULT=human"; echo "${f} is not a tfvars file"; exit 0; }
done <<< "${tracked}"

# Auto-eligible only if every added line is a bounded node size/count or an allowed instance type
# (t3.medium/t3.large; anything bigger, e.g. t3.xlarge, always needs a human).
added="$(git diff -U0 | grep -E '^\+[^+]' | sed 's/^+//')"
while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ -z "${line// }" || "${line}" =~ ^[[:space:]]*# ]] && continue
    if [[ "${line}" =~ ^[[:space:]]*(node_desired_size|node_max_size|node_min_size)[[:space:]]*=[[:space:]]*([0-9]+)[[:space:]]*(#.*)?$ ]]; then
        if [[ "${BASH_REMATCH[2]}" -gt "${MAX_NODES}" ]]; then
            echo "RESULT=human"; echo "${BASH_REMATCH[1]}=${BASH_REMATCH[2]} exceeds the auto limit of ${MAX_NODES}"; exit 0
        fi
    elif [[ "${line}" =~ ^[[:space:]]*instance_types[[:space:]]*=[[:space:]]*\[\"t3\.(medium|large)\"\][[:space:]]*(#.*)?$ ]]; then
        :
    else
        echo "RESULT=human"; echo "unrecognised change: ${line}"; exit 0
    fi
done <<< "${added}"

echo "RESULT=auto"; echo "only bounded node size/count or t3 instance type changes in tfvars (<= ${MAX_NODES} nodes)"
exit 0

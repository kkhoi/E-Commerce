// AI failure agent. Call it from `post { failure { aiFailureAgent(context: '...') } }`.
//
// Autonomy is chosen with the pipeline parameter AI_MODE (declare it in the Jenkinsfile):
//   off       do nothing
//   diagnose  1: read the log, run read-only kubectl checks, print a report
//   propose   2: also open a Pull Request with the fix (never touches main)
//   approve   3: also wait for a human to click "Merge & rerun" in Jenkins, merge the PR, rerun the jobs
//   auto      4: like approve, but skips the click when policy.sh says the change is low-risk
//             (only bounded node size/count or t3 instance type in tfvars); anything else still asks.
// AI_ATTEMPT (string param, default 0) is incremented on every automatic rerun; at maxAttempts the
// agent drops back to diagnose-only so a bad fix can never loop.
//
// Jobs the agent may rerun besides the failed one: env.AI_ALLOWED_JOBS or cfg.allowedJobs (comma separated job
// names, in run order) with optional cfg.jobHints / env.AI_JOB_HINTS describing them to the model.
// Agent needs: claude CLI, jq, curl, git; Bedrock access (or ANTHROPIC_API_KEY); a PAT credential.
def call(Map cfg = [:]) {
    String mode = (cfg.mode ?: params.AI_MODE ?: 'off').toString()
    if (mode == 'off') {
        return
    }
    int attempt = ((cfg.attempt ?: params.AI_ATTEMPT ?: '0').toString() as int)
    int maxAttempts = (cfg.maxAttempts ?: 2) as int
    String context = cfg.context ?: env.JOB_NAME
    String gitCredentialsId = cfg.gitCredentialsId ?: 'github-person'
    String gitRepo = cfg.gitRepo ?: 'https://github.com/kkhoi/E-Commerce.git'
    String model = cfg.model ?: env.CI_AI_MODEL ?: 'global.anthropic.claude-haiku-4-5-20251001-v1:0'
    String region = env.AWS_REGION ?: env.AWS_DEFAULT_REGION ?: 'ap-southeast-1'
    List<String> allowedJobs = (env.AI_ALLOWED_JOBS ?: cfg.allowedJobs ?: '').toString().split(',').collect { it.trim() }.findAll { it }

    try {
        String dir = pwd(tmp: true) + '/ai-agent'
        sh "mkdir -p '${dir}'"
        ['diagnose.sh', 'policy.sh', 'pr.sh'].each { writeFile file: "${dir}/${it}", text: libraryResource("ai-agent/${it}") }
        writeFile file: "${dir}/build.log", text: tailLog(currentBuild, 500)

        String jobHints = (cfg.jobHints ?: env.AI_JOB_HINTS ?: '').toString()
        withEnv(["CLAUDE_CODE_USE_BEDROCK=${env.ANTHROPIC_API_KEY ? '0' : '1'}", "AWS_REGION=${region}", "CI_AI_MODEL=${model}", "GIT_REPO=${gitRepo}",
                 "AI_ALLOWED_JOBS=${allowedJobs.join(',')}", "AI_JOB_HINTS=${jobHints}"]) {
            withCredentials([
                gitUsernamePassword(credentialsId: gitCredentialsId),
                usernamePassword(credentialsId: gitCredentialsId, usernameVariable: 'GH_USER', passwordVariable: 'GH_TOKEN')
            ]) {
                boolean canEdit = mode != 'diagnose' && attempt < maxAttempts && onMainCheckout()
                if (mode != 'diagnose' && !canEdit) {
                    echo "[ai-agent] edits disabled (attempt ${attempt}/${maxAttempts}, or workspace is not a checkout of main): diagnose only"
                }

                // Keep the agent's own output files (ai-*) out of policy.sh's "new files" check
                sh "rm -f ai-report.md ai-result.json ai-agent.err ai-pr.txt ai-pr-body.md; echo 'ai-*' >> \"\$(git rev-parse --git-path info/exclude)\" || true"
                sh "bash '${dir}/diagnose.sh' '${dir}/build.log' '${context}' ${canEdit}"
                archiveArtifacts artifacts: 'ai-report.md,ai-result.json', allowEmptyArchive: true

                if (!canEdit) {
                    return
                }

                String verdict = sh(returnStdout: true, script: "bash '${dir}/policy.sh'").trim()
                String policy = verdict.readLines()[0].replace('RESULT=', '')
                String reason = verdict.readLines().size() > 1 ? verdict.readLines()[1] : ''
                echo "[ai-agent] policy: ${policy} (${reason})"

                if (policy == 'none') {
                    return
                }
                if (policy == 'forbidden') {
                    sh 'git checkout -- . && git clean -fdq'
                    echo '[ai-agent] edits reverted'
                    return
                }

                String summary = sh(returnStdout: true, script: "jq -r '.summary' ai-result.json").trim()
                String rootCause = sh(returnStdout: true, script: "jq -r '.root_cause' ai-result.json").trim()
                writeFile file: 'ai-pr-body.md', text: """## AI fix for failed build

- Build: ${env.BUILD_URL}
- Root cause: ${rootCause}
- Summary: ${summary}
- Policy verdict: **${policy}** (${reason})
- Attempt: ${attempt + 1} of ${maxAttempts}

Created by the Jenkins AI failure agent. Review the diff before merging.
"""
                String branch = "ai-fix/${env.JOB_BASE_NAME}-${env.BUILD_NUMBER}".replaceAll('[^A-Za-z0-9/_.-]', '-')
                withEnv(["AI_PR_TITLE=ai-fix: ${rootCause} (${env.JOB_BASE_NAME} #${env.BUILD_NUMBER})"]) {
                    sh "bash '${dir}/pr.sh' create '${branch}' \"\$AI_PR_TITLE\" ai-pr-body.md"
                }
                List<String> pr = readFile('ai-pr.txt').trim().readLines()
                echo "[ai-agent] opened PR #${pr[0]}: ${pr[1]}"

                if (mode == 'propose') {
                    return
                }

                boolean autoMerge = mode == 'auto' && policy == 'auto'
                if (!autoMerge) {
                    timeout(time: 60, unit: 'MINUTES') {
                        input message: "Merge AI fix PR #${pr[0]} and rerun? ${pr[1]}", ok: 'Merge & rerun'
                    }
                }
                sh "bash '${dir}/pr.sh' merge '${pr[0]}'"
                echo "[ai-agent] PR #${pr[0]} merged${autoMerge ? ' automatically (low-risk policy)' : ''}"

                rerunJobs(attempt + 1, mode == 'auto', allowedJobs, dir)
            }
        }
    } catch (err) {
        // Never turn a failed build into a different failure, and a declined approval is not an error.
        echo "[ai-agent] stopped: ${err}"
    }
}

private boolean onMainCheckout() {
    // Fix PRs are cut from the current checkout, so it must be (an ancestor of) origin/main.
    return sh(returnStatus: true, script: 'git fetch -q origin main && git merge-base --is-ancestor HEAD origin/main') == 0
}

private void rerunJobs(int nextAttempt, boolean autoApprove, List<String> allowedJobs, String dir) {
    List<String> wanted = sh(returnStdout: true, script: "jq -r '.rebuild_jobs[]?' ai-result.json").trim().readLines()
    // Only jobs on the allowlist; the failed job itself is always rerun last, below.
    List<String> jobs = wanted.findAll { allowedJobs.contains(it) && it != env.JOB_NAME }

    // Other jobs first (e.g. terraform apply for a node-size fix), waiting for each to succeed.
    for (String j : jobs) {
        echo "[ai-agent] rerunning ${j}"
        def b = build job: j, wait: true, propagate: false, parameters: [
            booleanParam(name: 'AUTO_APPROVE', value: autoApprove),
            string(name: 'AI_ATTEMPT', value: nextAttempt.toString())
        ]
        if (b.result != 'SUCCESS') {
            echo "[ai-agent] ${j} finished ${b.result}; not rerunning ${env.JOB_NAME}"
            return
        }
    }

    // The failed job itself last, with its original parameters.
    List ps = []
    for (String k : params.keySet().toList()) {
        if (k == 'AI_ATTEMPT') {
            continue
        }
        def v = params[k]
        ps << (v instanceof Boolean ? booleanParam(name: k, value: v) : string(name: k, value: v.toString()))
    }
    ps << string(name: 'AI_ATTEMPT', value: nextAttempt.toString())
    echo "[ai-agent] rerunning ${env.JOB_NAME} (attempt ${nextAttempt})"
    build job: env.JOB_NAME, wait: false, parameters: ps
}

@NonCPS
private String tailLog(build, int lines) {
    return build.rawBuild.getLog(lines).join('\n')
}

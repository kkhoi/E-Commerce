@Library('e-commerce-shared@main') _

pipeline {
    agent {
        label 'agent3'
    }

    parameters {
        choice(
            name: 'AI_MODE',
            choices: ['diagnose', 'off', 'propose', 'approve', 'auto'],
            description: 'AI failure agent on build failure: diagnose = report only; propose = also open a fix PR; approve = merge after a click here and rerun; auto = merge low-risk fixes without a click'
        )
        string(name: 'AI_ATTEMPT', defaultValue: '0', description: 'Set by the AI agent on automatic reruns; leave as 0')
        string(name: 'CLUSTER_NAME', defaultValue: 'shoppingapp-dev', description: 'EKS cluster name')
        string(name: 'AWS_REGION',   defaultValue: 'ap-southeast-1',   description: 'AWS region')
        string(name: 'NAMESPACE',    defaultValue: 'webapps-dev',      description: 'Target namespace for the app')
    }

    environment {
        AWS_DEFAULT_REGION = "${params.AWS_REGION}"
        // Failure analysis runs on Bedrock using agent3's instance profile (no API key).
        // CLAUDE_CODE_USE_BEDROCK = '1'
        // AWS_REGION = "${params.AWS_REGION}"
        // Bedrock inference profile ID for Claude. Empty = AI analysis is skipped.
        // CI_AI_MODEL = 'global.anthropic.claude-haiku-4-5-20251001-v1:0'
    }

    stages {
        stage('Configure kubectl') {
            steps {
                sh '''#!/bin/bash
                    set -euo pipefail
                    aws sts get-caller-identity
                    aws eks update-kubeconfig --name "${CLUSTER_NAME}" --region "${AWS_REGION}"
                    kubectl cluster-info
                '''
            }
        }

        stage('Deploy To EKS') {
            steps {
                sh '''#!/bin/bash
                    set -euo pipefail
                    kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -
                    kubectl apply -k kustomize/base/

                    if ! kubectl rollout status deployment/frontend -n "${NAMESPACE}" --timeout=120s; then
                        echo "Frontend rollout timed out. Collecting diagnostics..."
                        {
                            kubectl get pods -n "${NAMESPACE}" -o wide || true
                            kubectl describe deployment/frontend -n "${NAMESPACE}" || true
                            kubectl describe pods -n "${NAMESPACE}" -l app=frontend || true
                            kubectl logs -n "${NAMESPACE}" -l app=frontend --tail=200 || true
                            kubectl get events -n "${NAMESPACE}" --sort-by=.lastTimestamp | tail -30 || true
                        } 2>&1 | tee diag.txt
                        exit 1
                    fi

                    kubectl get svc -n "${NAMESPACE}"
                '''
            }
        }
    }

    post {
        failure {
            aiFailureAgent(
                context: "Deploy to ${params.CLUSTER_NAME}/${params.NAMESPACE}",
                allowedJobs: 'EKS-cluster',
                jobHints: "Job 'EKS-cluster' runs terraform apply for the shoppingapp-dev EKS cluster (node group size / instance type) using terraform/environments/dev.tfvars."
            )
        }
        cleanup {
            sh 'rm -f diag.txt'
        }
    }
}

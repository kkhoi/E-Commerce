pipeline {
    agent {
        label 'agent3'
    }

    parameters {
        string(name: 'CLUSTER_NAME', defaultValue: 'shoppingapp-dev', description: 'EKS cluster name')
        string(name: 'AWS_REGION',   defaultValue: 'ap-southeast-1',   description: 'AWS region')
        string(name: 'NAMESPACE',    defaultValue: 'webapps-dev',      description: 'Target namespace for the app')
    }

    environment {
        AWS_DEFAULT_REGION = "${params.AWS_REGION}"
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
            withCredentials([string(credentialsId: 'anthropic-api-key', variable: 'ANTHROPIC_API_KEY')]) {
                sh 'bash jenkins/ai-analyze.sh diag.txt "Deploy to ${CLUSTER_NAME}/${NAMESPACE}" || true'
            }
        }
        cleanup {
            sh 'rm -f diag.txt'
        }
    }
}

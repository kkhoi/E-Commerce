pipeline {
    agent {
            label 'agent2'
    }

    stages {
        stage('Build & Tag Docker Image') {
            steps {
                script {
                    withDockerRegistry(credentialsId: 'docker-cred', toolName: 'docker') {
                        sh "docker build -t khoi2010/recommendationservice:${BUILD_NUMBER} -t khoi2010/recommendationservice:latest recommendationservice/."
                    }
                }
            }
        }
        
        stage('Push Docker Image') {
            steps {
                script {
                    withDockerRegistry(credentialsId: 'docker-cred', toolName: 'docker') {
                        sh "docker push khoi2010/recommendationservice:${BUILD_NUMBER}"
                        sh "docker push khoi2010/recommendationservice:latest"
                    }
                }
            }
        }

        stage('Update Manifest on Main') {
            steps {
                withCredentials([gitUsernamePassword(credentialsId: 'github-dxc')]) {
                    sh '''#!/bin/bash
                        set -euo pipefail
                        rm -rf main-repo

                        GIT_REPO="https://github.dxc.com/knguyen308/E-Commerce.git"
                        SERVICE_NAME="recommendationservice"
                        IMAGE_NAME="khoi2010/recommendationservice"
                        IMAGE_TAG="${BUILD_NUMBER}"

                        git clone --branch main --single-branch ${GIT_REPO} main-repo
                        cd main-repo

                        # Update the centralized images: transformer in kustomization.yml.
                        # Per-service Deployment YAMLs still carry a tag, but kustomize
                        # overrides it from the images: block at render time, so this is
                        # the only place that needs to change for a release.
                        MANIFEST="kustomize/base/kustomization.yml"
                        ESCAPED_NAME=$(printf '%s' "${IMAGE_NAME}" | sed 's|/|\\/|g')
                        sed -i "/^- name: ${ESCAPED_NAME}$/{n;s|newTag:.*|newTag: \"${IMAGE_TAG}\"|;}" "${MANIFEST}"

                        git config user.email "jenkins@ci.local"
                        git config user.name "Jenkins CI"
                        git add "${MANIFEST}"
                        git diff --cached --quiet && echo "No changes" && exit 0
                        git commit -m "chore(${SERVICE_NAME}): update image to ${IMAGE_TAG}"
                        git push origin main
                    '''
                }
            }
        }
    }
}
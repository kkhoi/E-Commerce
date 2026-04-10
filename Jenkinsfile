pipeline {
    agent {
            label 'agent2'
    }

    stages {
        stage('Build & Tag Docker Image') {
            steps {
                script {
                    withDockerRegistry(credentialsId: 'docker-cred', toolName: 'docker') {
                        sh "docker build -t khoi2010/productcatalogservice:${BUILD_NUMBER} -t khoi2010/productcatalogservice:latest productcatalogservice/."
                    }
                }
            }
        }
        
        stage('Push Docker Image') {
            steps {
                script {
                    withDockerRegistry(credentialsId: 'docker-cred', toolName: 'docker') {
                        sh "docker push khoi2010/productcatalogservice:${BUILD_NUMBER}"
                        sh "docker push khoi2010/productcatalogservice:latest"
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
                        SERVICE_NAME="productcatalogservice"
                        IMAGE_NAME="khoi2010/productcatalogservice"
                        IMAGE_TAG="${BUILD_NUMBER}"

                        git clone --branch main --single-branch ${GIT_REPO} main-repo
                        cd main-repo

                        MANIFEST="kustomize/base/${SERVICE_NAME}.yml"
                        [ ! -f "${MANIFEST}" ] && MANIFEST="kustomize/base/${SERVICE_NAME}.yaml"

                        sed -i "s|image: ${IMAGE_NAME}:.*|image: ${IMAGE_NAME}:${IMAGE_TAG}|g" "${MANIFEST}"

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
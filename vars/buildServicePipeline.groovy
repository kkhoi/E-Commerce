def call(Map config = [:]) {
    String serviceName = required(config, 'serviceName')
    String imageName = config.imageName ?: "khoi2010/${serviceName}"
    String buildContext = required(config, 'buildContext')
    String agentLabel = config.agentLabel ?: 'agent3'
    String dockerCredentialsId = config.dockerCredentialsId ?: 'docker-cred'
    String gitCredentialsId = config.gitCredentialsId ?: 'github-person'
    String gitRepo = config.gitRepo ?: 'https://github.com/kkhoi/E-Commerce.git'
    String manifestPath = config.manifestPath ?: 'kustomize/base/kustomization.yml'
    int pushRetryCount = (config.pushRetryCount ?: 3) as int

    pipeline {
        agent {
            label agentLabel
        }

        options {
            timestamps()
            timeout(time: 30, unit: 'MINUTES')
            disableConcurrentBuilds()
        }

        environment {
            SERVICE_NAME = "${serviceName}"
            IMAGE_NAME = "${imageName}"
            BUILD_CONTEXT = "${buildContext}"
            GIT_REPO = "${gitRepo}"
            MANIFEST_PATH = "${manifestPath}"
            PUSH_RETRY_COUNT = "${pushRetryCount}"
        }

        stages {
            stage('Build & Push Image') {
                steps {
                    withCredentials([usernamePassword(credentialsId: dockerCredentialsId, usernameVariable: 'DOCKER_USER', passwordVariable: 'DOCKER_PASS')]) {
                        sh '''#!/bin/bash
                            set -euo pipefail
                            trap 'docker logout || true' EXIT

                            echo "${DOCKER_PASS}" | docker login -u "${DOCKER_USER}" --password-stdin
                            docker build -t "${IMAGE_NAME}:${BUILD_NUMBER}" -t "${IMAGE_NAME}:latest" "${BUILD_CONTEXT}"
                            docker push "${IMAGE_NAME}:${BUILD_NUMBER}"
                            docker push "${IMAGE_NAME}:latest"
                            docker image rm "${IMAGE_NAME}:${BUILD_NUMBER}" "${IMAGE_NAME}:latest" || true
                        '''
                    }
                }
            }

            stage('Update Manifest on Main') {
                steps {
                    withCredentials([gitUsernamePassword(credentialsId: gitCredentialsId)]) {
                        sh '''#!/bin/bash
                            set -euo pipefail
                            rm -rf main-repo

                            git clone --branch main --single-branch "${GIT_REPO}" main-repo
                            cd main-repo

                            awk -v image_name="${IMAGE_NAME}" -v image_tag="${BUILD_NUMBER}" -v q='"' '
                                $0 == "- name: " image_name {
                                    print
                                    getline
                                    print "  newTag: " q image_tag q
                                    next
                                }
                                { print }
                            ' "${MANIFEST_PATH}" > "${MANIFEST_PATH}.tmp"
                            mv "${MANIFEST_PATH}.tmp" "${MANIFEST_PATH}"

                            # Guard: fail early if the tag was not substituted correctly
                            if ! grep -q "  newTag: \\"${BUILD_NUMBER}\\"" "${MANIFEST_PATH}"; then
                                echo "ERROR: failed to write newTag ${BUILD_NUMBER} for ${IMAGE_NAME}"
                                exit 1
                            fi

                            git config user.email "jenkins@ci.local"
                            git config user.name "Jenkins CI"
                            git add "${MANIFEST_PATH}"
                            git diff --cached --quiet && echo "No changes" && exit 0
                            git commit -m "chore(${SERVICE_NAME}): update image to ${BUILD_NUMBER} [skip ci]"

                            for attempt in $(seq 1 "${PUSH_RETRY_COUNT}"); do
                                if git push origin main; then
                                    exit 0
                                fi

                                if [ "${attempt}" -eq "${PUSH_RETRY_COUNT}" ]; then
                                    echo "git push origin main failed after ${PUSH_RETRY_COUNT} attempts"
                                    exit 1
                                fi

                                git pull --rebase origin main
                            done
                        '''
                    }
                }
            }
        }

        post {
            always {
                script {
                    // No workspace means the pod agent never started; deleteDir would only mask the real error
                    if (env.WORKSPACE) {
                        deleteDir()
                    }
                }
            }
        }
    }
}

private String required(Map config, String key) {
    def value = config[key]
    if (value == null || value.toString().trim().isEmpty()) {
        error("Missing required config key: ${key}")
    }
    value.toString()
}

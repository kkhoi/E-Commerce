def call(Map config = [:]) {
    String serviceName = required(config, 'serviceName')
    String imageName = config.imageName ?: "khoi2010/${serviceName}"
    String buildContext = required(config, 'buildContext')
    String kubernetesCloud = config.kubernetesCloud ?: 'shoppingapp-build'
    String kanikoImage = config.kanikoImage ?: 'gcr.io/kaniko-project/executor:debug'
    String dockerCredentialsId = config.dockerCredentialsId ?: 'docker-cred'
    String gitCredentialsId = config.gitCredentialsId ?: 'github-dxc'
    String gitRepo = config.gitRepo ?: 'https://github.com/kkhoi/E-Commerce.git'
    String manifestPath = config.manifestPath ?: 'kustomize/base/kustomization.yml'
    int pushRetryCount = (config.pushRetryCount ?: 3) as int

    pipeline {
        agent {
            kubernetes {
                cloud kubernetesCloud
                defaultContainer 'jnlp'
                idleMinutes 1
                yaml """
apiVersion: v1
kind: Pod
spec:
  containers:
    - name: kaniko
      image: ${kanikoImage}
      command: ["sleep"]
      args: ["9999999"]
      resources:
        requests:
          cpu: "500m"
          memory: "512Mi"
        limits:
          cpu: "1500m"
          memory: "2Gi"
"""
            }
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
            stage('Build & Push Image (Kaniko)') {
                steps {
                    withCredentials([usernamePassword(credentialsId: dockerCredentialsId, usernameVariable: 'DOCKER_USER', passwordVariable: 'DOCKER_PASS')]) {
                        script {
                            String auth = "${DOCKER_USER}:${DOCKER_PASS}".bytes.encodeBase64().toString()
                            String configJson = groovy.json.JsonOutput.toJson([
                                auths: ['https://index.docker.io/v1/': [auth: auth]]
                            ])
                            writeFile file: 'kaniko-config.json', text: configJson
                        }
                    }
                    container('kaniko') {
                        sh '''#!/busybox/sh
                            set -eu
                            mkdir -p /kaniko/.docker
                            cp kaniko-config.json /kaniko/.docker/config.json
                            /kaniko/executor \
                                --context "dir://$(pwd)/${BUILD_CONTEXT}" \
                                --destination "${IMAGE_NAME}:${BUILD_NUMBER}" \
                                --destination "${IMAGE_NAME}:latest" \
                                --cache=true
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

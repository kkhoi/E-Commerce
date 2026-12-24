# Jenkins controller image.
# Upgrade: bump a version below (or pass --build-arg) and rebuild with --pull; the
# controller state lives in the /var/jenkins_home volume and survives rebuilds.
ARG JENKINS_TAG=lts-jdk21
FROM jenkins/jenkins:${JENKINS_TAG}

USER root

# TARGETARCH is set automatically by BuildKit (amd64 / arm64)
ARG TARGETARCH=amd64
ARG TERRAFORM_VERSION=1.10.5
# Empty = latest AWS CLI v2; set e.g. 2.27.0 to pin
ARG AWSCLI_VERSION=

# Overwrite plugins already in the jenkins_home volume with the ones baked into
# this image, so rebuilding the image actually upgrades them.
ENV PLUGINS_FORCE_UPGRADE=true

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
        jq \
        less \
        unzip \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_${TARGETARCH}.zip" -o /tmp/terraform.zip \
    && unzip /tmp/terraform.zip terraform -d /usr/local/bin \
    && rm /tmp/terraform.zip

RUN case "${TARGETARCH}" in arm64) AWS_ARCH=aarch64 ;; *) AWS_ARCH=x86_64 ;; esac \
    && curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${AWS_ARCH}${AWSCLI_VERSION:+-${AWSCLI_VERSION}}.zip" -o /tmp/awscliv2.zip \
    && unzip -q /tmp/awscliv2.zip -d /tmp \
    && /tmp/aws/install --update \
    && rm -rf /tmp/aws /tmp/awscliv2.zip

COPY plugins.txt /usr/share/jenkins/ref/plugins.txt
RUN jenkins-plugin-cli --plugin-file /usr/share/jenkins/ref/plugins.txt

HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --retries=3 \
    CMD curl -fsS "http://localhost:8080${JENKINS_PREFIX:-}/login" -o /dev/null || exit 1

USER jenkins

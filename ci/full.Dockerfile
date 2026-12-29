# The errand-x64-quark-full / errand-arm-quark-full runner: the backend and frontend images
# together, plus Android and the Actions runner. The workflow copies
# linux/apt-packages.txt into this directory before the build.

# Ubuntu 22.04, the release linux/AppImageBuilder.yml bundles libraries from. The
# Linux bundle links against the build host's glibc and GTK, so it has to be built on
# the release it ships with.
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    PATH=/opt/flutter/bin:/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    PUB_CACHE=/home/runner/.pub-cache \
    RUNNER_TOOL_CACHE=/opt/hostedtoolcache \
    FLUTTER_HOME=/opt/flutter \
    ANDROID_HOME=/opt/android-sdk \
    ANDROID_SDK_ROOT=/opt/android-sdk

SHELL ["/bin/bash", "-c"]
ARG TARGETARCH

# One layer per part, from what changes least to what changes most: a changed layer
# rebuilds every layer after it. Each ARG sits right above the RUN that reads it, because
# a changed ARG rebuilds every RUN below it. ci/README.md (Layers) has the rest.
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; base_packages; create_runner_user

RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_backend_packages

# No default: ci-image.yml passes the major of test.yml's postgres service containers.
ARG POSTGRES_CLIENT_VERSION
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_postgres_client

RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    --mount=type=bind,source=apt-packages.txt,target=/tmp/apt-packages.txt \
    source /tmp/common.sh; install_desktop_packages

# Android SDK, no defaults: ci-image.yml passes compileSdk and buildToolsVersion from
# android/app/build.gradle.kts, the command-line tools from the Makefile, and the NDK
# from the Flutter release.
ARG ANDROID_PLATFORM
ARG ANDROID_BUILD_TOOLS_VERSION
ARG ANDROID_CMDLINE_TOOLS_VERSION
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_android_sdk

ARG ANDROID_NDK_VERSION
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_android_ndk

ARG NODE_VERSION=24.22.2
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_node

ARG YQ_VERSION
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_yq

ARG FLUTTER_VERSION=3.47.8
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_runner_flutter

RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_flutter_android

ARG GO_VERSION=1.27.5
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_go

ARG GOLANGCI_LINT_VERSION=v2.15.0
ARG GOVULNCHECK_VERSION=v1.9.0
ARG SQLC_VERSION=v1.31.1
ARG SWAG_VERSION=v1.16.6
ARG RESTIC_VERSION=v0.18.0
ARG LIVEKIT_VERSION=v1.14.1
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_restic; install_livekit; install_go_tools

ARG DOCKER_VERSION
ARG RUNNER_VERSION
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_runner

WORKDIR /home/runner
USER runner
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    export HOME=/tmp/check; mkdir "$HOME"; source /tmp/common.sh; check_backend; check_frontend; check_android; check_runner; rm -rf "$HOME"

CMD ["/home/runner/run.sh"]

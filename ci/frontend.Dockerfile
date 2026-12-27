# The errand-x64-quark-frontend / errand-arm-quark-frontend runner. Flutter, Node, the
# Linux desktop packages, the Docker client, and the Actions runner.

# Ubuntu 22.04, the release linux/AppImageBuilder.yml bundles libraries from. The
# Linux bundle links against the build host's glibc and GTK, so it has to be built on
# the release it ships with.
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    PATH=/opt/flutter/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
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

ARG DOCKER_VERSION
ARG RUNNER_VERSION
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_runner

WORKDIR /home/runner
USER runner
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    export HOME=/tmp/check; mkdir "$HOME"; source /tmp/common.sh; check_frontend; check_runner; rm -rf "$HOME"

CMD ["/home/runner/run.sh"]

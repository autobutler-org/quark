# The errand-x64-quark-backend / errand-arm-quark-backend runner. Go, Node, Docker, the
# backend tools, and the Actions runner.

# Ubuntu 22.04, the release linux/AppImageBuilder.yml bundles libraries from. The
# Linux bundle links against the build host's glibc and GTK, so it has to be built on
# the release it ships with.
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    PATH=/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    RUNNER_TOOL_CACHE=/opt/hostedtoolcache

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

ARG NODE_VERSION=24.22.2
RUN --mount=type=bind,source=common.sh,target=/tmp/common.sh \
    source /tmp/common.sh; install_node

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
    export HOME=/tmp/check; mkdir "$HOME"; source /tmp/common.sh; check_backend; check_runner; rm -rf "$HOME"

CMD ["/home/runner/run.sh"]

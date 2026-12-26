#! /usr/bin/env bash
# cspell:words sourceline warty

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/check-ci-image-ubuntu-test.bash

Verifies scripts/check-ci-image-ubuntu.bash against the repository and offline
fixtures covering matching releases, Dockerfile release mismatches, AppImage
suite changes, inconsistent suites, unknown suites, and non-Ubuntu bases.
USAGE
    exit 0
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${REPO_ROOT}/scripts/check-ci-image-ubuntu.bash"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/check-ci-image-ubuntu-test.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

write_fixture() {
    local dir="$1"
    local suite="$2"
    local backend_from="$3"
    local frontend_from="$4"
    local full_from="$5"
    local updates_suite="${6:-${suite}-updates}"
    local security_suite="${7:-${suite}-security}"

    mkdir -p "${dir}/linux" "${dir}/ci"
    cat > "${dir}/linux/AppImageBuilder.yml" <<EOF
version: 1
AppDir:
  app_info:
    id: org.autobutler.quark
  apt:
    arch: '{{LINUX_DEB_ARCH}}'
    sources:
      - sourceline: 'deb [arch={{LINUX_DEB_ARCH}}] {{APPIMAGE_APT_MIRROR}} ${suite} main universe'
        key_url: 'https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x871920D1991BC93C'
      - sourceline: 'deb [arch={{LINUX_DEB_ARCH}}] {{APPIMAGE_APT_MIRROR}} ${updates_suite} main universe'
      - sourceline: 'deb [arch={{LINUX_DEB_ARCH}}] {{APPIMAGE_APT_MIRROR}} ${security_suite} main universe'
    include:
      - libgtk-3-0
EOF

    printf '# backend\nFROM %s\n' "${backend_from}" > "${dir}/ci/backend.Dockerfile"
    printf '# frontend\nFROM %s\n' "${frontend_from}" > "${dir}/ci/frontend.Dockerfile"
    printf '# full\nFROM %s\n' "${full_from}" > "${dir}/ci/full.Dockerfile"
}

expect_pass() {
    local name="$1"
    local target_dir="$2"
    local out status

    set +e
    out="$("${SCRIPT}" "${target_dir}" 2>&1)"
    status=$?
    set -e

    if [[ "${status}" -ne 0 ]]; then
        echo "FAIL [${name}]: exit ${status}, want 0; output: ${out}" >&2
        exit 1
    fi
    echo "PASS [${name}]"
}

expect_fail() {
    local name="$1"
    local target_dir="$2"
    shift 2
    local out status needle

    set +e
    out="$("${SCRIPT}" "${target_dir}" 2>&1)"
    status=$?
    set -e

    if [[ "${status}" -eq 0 ]]; then
        echo "FAIL [${name}]: exit 0, want non-zero; output: ${out}" >&2
        exit 1
    fi
    for needle in "$@"; do
        if [[ "${out}" != *"${needle}"* ]]; then
            echo "FAIL [${name}]: output missing '${needle}'; got: ${out}" >&2
            exit 1
        fi
    done
    echo "PASS [${name}]"
}

# 1. Real repository files pass.
expect_pass "repository files match" "${REPO_ROOT}"

# 2. Matching jammy / 22.04 fixture passes.
write_fixture "${TMP_DIR}/jammy_ok" "jammy" "ubuntu:22.04" "ubuntu:22.04" "ubuntu:22.04"
expect_pass "jammy and ubuntu:22.04 match" "${TMP_DIR}/jammy_ok"

# 3. Matching noble / 24.04 fixture (including --platform and digest) passes.
write_fixture "${TMP_DIR}/noble_ok" "noble" \
    "ubuntu:24.04" \
    "--platform=linux/amd64 ubuntu:24.04 AS base" \
    "ubuntu:24.04@sha256:0000000000000000000000000000000000000000000000000000000000000000"
expect_pass "noble and ubuntu:24.04 match" "${TMP_DIR}/noble_ok"

# 4. Renovate-style bump to ubuntu:26.04 fails naming file, actual, and expected release.
write_fixture "${TMP_DIR}/bump_2604" "jammy" "ubuntu:26.04" "ubuntu:22.04" "ubuntu:22.04"
expect_fail "backend bumped to 26.04 fails" "${TMP_DIR}/bump_2604" \
    "ci/backend.Dockerfile" "26.04" "22.04"

# 5. Bump of frontend and full to ubuntu:24.04 reports both files.
write_fixture "${TMP_DIR}/bump_2404" "jammy" "ubuntu:22.04" "ubuntu:24.04" "ubuntu:24.04"
expect_fail "frontend and full bumped to 24.04 fail" "${TMP_DIR}/bump_2404" \
    "ci/frontend.Dockerfile" "ci/full.Dockerfile" "24.04" "22.04"

# 6. AppImageBuilder.yml moves to noble while image files stay on 22.04.
write_fixture "${TMP_DIR}/recipe_moved" "noble" "ubuntu:22.04" "ubuntu:22.04" "ubuntu:22.04"
expect_fail "AppImageBuilder.yml suite moved without image files fails" "${TMP_DIR}/recipe_moved" \
    "ci/backend.Dockerfile" "ci/frontend.Dockerfile" "ci/full.Dockerfile" "22.04" "24.04"

# 7. Inconsistent suites across AppDir.apt.sources fail.
write_fixture "${TMP_DIR}/inconsistent_suites" "jammy" \
    "ubuntu:22.04" "ubuntu:22.04" "ubuntu:22.04" "noble-updates" "jammy-security"
expect_fail "inconsistent apt suites fail" "${TMP_DIR}/inconsistent_suites" \
    "inconsistent Ubuntu suites" "jammy" "noble"

# 8. Unknown Ubuntu suite codename fails clearly.
write_fixture "${TMP_DIR}/unknown_suite" "warty" "ubuntu:22.04" "ubuntu:22.04" "ubuntu:22.04"
expect_fail "unknown Ubuntu suite fails" "${TMP_DIR}/unknown_suite" \
    "unknown Ubuntu suite 'warty'"

# 9. Non-Ubuntu base image fails clearly.
write_fixture "${TMP_DIR}/debian_base" "jammy" "ubuntu:22.04" "debian:stable-slim" "ubuntu:22.04"
expect_fail "non-Ubuntu base image fails" "${TMP_DIR}/debian_base" \
    "ci/frontend.Dockerfile" "debian:stable-slim" "ubuntu:22.04"

echo "check-ci-image-ubuntu tests OK"

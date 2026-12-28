#! /usr/bin/env bash

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: test/chaos/powercut/image_test.bash

Runs `make test/chaos/powercut` with a stand-in for docker and checks that it
pulls the published image and builds one only when the pull fails. It needs no
Docker daemon. Run `make test/chaos/powercut/image` to get the same.
USAGE
    exit 0
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# Under build/, which git ignores. Every run writes the same files again.
WORK="${REPO_ROOT}/build/powercut-image-test"
mkdir -p "${WORK}/bin"

cat >"${WORK}/bin/docker" <<'DOCKER'
#! /usr/bin/env bash
echo "$*" >>"${LOG}"
[[ "$1" != "pull" || "${PULL}" == "ok" ]]
DOCKER
cat >"${WORK}/bin/go" <<'GO'
#! /usr/bin/env bash
[[ "$1" != "env" ]] || echo amd64
GO
chmod +x "${WORK}/bin/docker" "${WORK}/bin/go"

fail() {
    echo "FAIL: $1" >&2
    cat "${WORK}/output" "${LOG}" >&2
    exit 1
}

# run <ok|error>: what docker pull answers.
run() {
    export PULL="$1" LOG="${WORK}/docker-$1.log"
    : >"${LOG}"
    PATH="${WORK}/bin:${PATH}" "${MAKE:-make}" -C "${REPO_ROOT}" test/chaos/powercut \
        GO="${WORK}/bin/go" >"${WORK}/output" 2>&1 || fail "make failed when docker pull answered $1"
}

image="ghcr.io/autobutler-org/quark/powercut:$(cat "${REPO_ROOT}"/test/chaos/powercut/{Dockerfile,lazyfs.patch} | git hash-object --stdin)-amd64"

run ok
grep -qx "pull ${image}" "${LOG}" || fail "did not pull ${image}"
if grep -q '^build ' "${LOG}"; then fail "built an image it had pulled"; fi
grep -q "^run .* ${image} run-powercut$" "${LOG}" || fail "did not run the pulled image"

run error
grep -q "^build .*${image}" "${LOG}" || fail "did not build the image it could not pull"
grep -q "^run .* ${image} run-powercut$" "${LOG}" || fail "did not run the image it built"

echo "powercut image tests OK"

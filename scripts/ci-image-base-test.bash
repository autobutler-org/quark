#! /usr/bin/env bash

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/ci-image-base-test.bash

Verifies scripts/ci-image-base.bash against offline JSON fixtures covering
canceled runs, workflow_dispatch bases, PR/merge_group exclusion, re-runs,
same-SHA exclusion, and fail-open behavior on invalid or empty payloads.
USAGE
    exit 0
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${REPO_ROOT}/scripts/ci-image-base.bash"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ci-image-base-test.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
SHA_C="cccccccccccccccccccccccccccccccccccccccc"
SHA_D="dddddddddddddddddddddddddddddddddddddddd"
SHA_CURR="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"

run_case() {
    local name="$1"
    local run_number="$2"
    local head_sha="$3"
    local want="$4"
    local fixture="$5"
    local got status

    set +e
    got="$(GITHUB_RUN_NUMBER="${run_number}" GITHUB_SHA="${head_sha}" "${SCRIPT}" --runs-json "${fixture}" 2>/dev/null)"
    status=$?
    set -e

    if [[ "${status}" -ne 0 ]]; then
        echo "FAIL [${name}]: exit ${status}, want 0" >&2
        exit 1
    fi
    if [[ "${got}" != "${want}" ]]; then
        echo "FAIL [${name}]: got '${got}', want '${want}'" >&2
        exit 1
    fi
    echo "PASS [${name}]"
}

cat > "${TMP_DIR}/normal.json" <<EOF
{
  "workflow_runs": [
    {"run_number": 20, "event": "push", "conclusion": "success", "head_sha": "${SHA_B}"},
    {"run_number": 10, "event": "push", "conclusion": "success", "head_sha": "${SHA_A}"}
  ]
}
EOF
run_case "normal push returns prior success" 21 "${SHA_CURR}" "${SHA_B}" "${TMP_DIR}/normal.json"

cat > "${TMP_DIR}/canceled_and_failed.json" <<EOF
{
  "workflow_runs": [
    {"run_number": 32, "event": "push", "conclusion": "failure", "head_sha": "${SHA_D}"},
    {"run_number": 31, "event": "push", "conclusion": "cancelled", "head_sha": "${SHA_C}"},
    {"run_number": 30, "event": "push", "conclusion": "success", "head_sha": "${SHA_A}"}
  ]
}
EOF
run_case "skips canceled and failed runs" 33 "${SHA_CURR}" "${SHA_A}" "${TMP_DIR}/canceled_and_failed.json"

cat > "${TMP_DIR}/dispatch.json" <<EOF
{
  "workflow_runs": [
    {"run_number": 41, "event": "workflow_dispatch", "conclusion": "success", "head_sha": "${SHA_C}"},
    {"run_number": 40, "event": "push", "conclusion": "success", "head_sha": "${SHA_A}"}
  ]
}
EOF
run_case "accepts workflow_dispatch success" 42 "${SHA_CURR}" "${SHA_C}" "${TMP_DIR}/dispatch.json"

cat > "${TMP_DIR}/ignores_non_publish.json" <<EOF
{
  "workflow_runs": [
    {"run_number": 52, "event": "pull_request", "conclusion": "success", "head_sha": "${SHA_D}"},
    {"run_number": 51, "event": "merge_group", "conclusion": "success", "head_sha": "${SHA_C}"},
    {"run_number": 50, "event": "push", "conclusion": "success", "head_sha": "${SHA_A}"}
  ]
}
EOF
run_case "ignores pull_request and merge_group runs" 53 "${SHA_CURR}" "${SHA_A}" "${TMP_DIR}/ignores_non_publish.json"

cat > "${TMP_DIR}/unsorted_rerun.json" <<EOF
{
  "workflow_runs": [
    {"run_number": 60, "event": "push", "conclusion": "success", "head_sha": "${SHA_A}"},
    {"run_number": 75, "event": "push", "conclusion": "success", "head_sha": "${SHA_D}"},
    {"run_number": 65, "event": "push", "conclusion": "success", "head_sha": "${SHA_B}"}
  ]
}
EOF
run_case "ignores runs >= current run_number and picks max_by(run_number)" 70 "${SHA_CURR}" "${SHA_B}" "${TMP_DIR}/unsorted_rerun.json"

cat > "${TMP_DIR}/same_sha.json" <<EOF
{
  "workflow_runs": [
    {"run_number": 81, "event": "push", "conclusion": "success", "head_sha": "${SHA_CURR}"},
    {"run_number": 80, "event": "push", "conclusion": "success", "head_sha": "${SHA_A}"}
  ]
}
EOF
run_case "skips same head_sha" 82 "${SHA_CURR}" "${SHA_A}" "${TMP_DIR}/same_sha.json"

cat > "${TMP_DIR}/empty.json" <<EOF
{
  "workflow_runs": []
}
EOF
run_case "empty list fails open" 90 "${SHA_CURR}" "" "${TMP_DIR}/empty.json"

cat > "${TMP_DIR}/bad_sha.json" <<EOF
{
  "workflow_runs": [
    {"run_number": 89, "event": "push", "conclusion": "success", "head_sha": "not-a-sha"}
  ]
}
EOF
run_case "malformed SHA fails open" 90 "${SHA_CURR}" "" "${TMP_DIR}/bad_sha.json"

printf '{not valid json' > "${TMP_DIR}/invalid.json"
run_case "invalid JSON fails open" 90 "${SHA_CURR}" "" "${TMP_DIR}/invalid.json"

run_case "missing fixture file fails open" 90 "${SHA_CURR}" "" "${TMP_DIR}/does-not-exist.json"

echo "ci-image-base tests OK"

#! /usr/bin/env bash

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/ci-image-tag-test.bash

Verifies that scripts/ci-image-tag.bash gives latest to main alone and every
other ref a valid tag of its own.
USAGE
    exit 0
fi

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ci-image-tag.bash"

expect_tag() {
    local ref="$1"
    local want="$2"
    local got
    got="$("${SCRIPT}" "${ref}")"
    if [[ "${got}" != "${want}" ]]; then
        echo "FAIL [${ref}]: got '${got}', want '${want}'" >&2
        exit 1
    fi
    if ! [[ "${got}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
        echo "FAIL [${ref}]: '${got}' is not a valid image tag" >&2
        exit 1
    fi
    echo "PASS [${ref}]"
}

expect_tag refs/heads/main latest
expect_tag refs/heads/5658_split-ci-images branch-5658_split-ci-images
expect_tag refs/heads/fix/123-thing branch-fix-123-thing
# None of these may move latest.
expect_tag refs/heads/latest branch-latest
expect_tag refs/heads/feat/main branch-feat-main
expect_tag refs/tags/main branch-refs-tags-main
# shellcheck disable=SC2016 # a branch name may hold shell syntax
expect_tag 'refs/heads/a$(id)+é' branch-a--id----
long="$(printf 'x%.0s' {1..200})"
expect_tag "refs/heads/${long}" "branch-${long:0:121}"

if "${SCRIPT}" >/dev/null 2>&1; then
    echo "FAIL [no ref]: exit 0, want non-zero" >&2
    exit 1
fi
echo "PASS [no ref]"

echo "ci-image-tag tests OK"

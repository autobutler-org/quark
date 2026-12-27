#! /usr/bin/env bash

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" || $# -ne 1 || -z "${1:-}" ]]; then
    cat >&2 <<'USAGE'
Usage: scripts/ci-image-tag.bash REF

Prints the tag ci-image.yml publishes the images of a full git ref under, such as
refs/heads/fix/123-thing: latest for main, and branch-<name> for anything else, so
a manual build on a branch never moves latest.
USAGE
    [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && exit 0
    exit 2
fi

if [[ "$1" == refs/heads/main ]]; then
    echo latest
    exit 0
fi

# An image tag holds [A-Za-z0-9_.-] and at most 128 characters. The C locale makes a
# multibyte character the same number of dashes on every machine.
export LC_ALL=C
name="branch-${1#refs/heads/}"
name="${name//[^A-Za-z0-9_.-]/-}"
echo "${name:0:128}"

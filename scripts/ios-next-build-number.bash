#! /usr/bin/env bash

# Prints the next App Store Connect build number for the current marketing version.
#
# Build numbers must be unique and strictly increasing within a marketing version, and
# App Store Connect never frees one once consumed. Asking it what it already has is the
# only way to be certain; a counter or a clock can collide or run backwards.
#
# Only the number goes to stdout, so callers can capture it directly. Everything else
# goes to stderr.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=scripts/ios-asc-auth.bash
source "${SCRIPT_DIR}/ios-asc-auth.bash"

usage() {
    cat <<'USAGE'
Usage: scripts/ios-next-build-number.bash [--version X.Y.Z] [--bundle-id ID]

Prints the next unused App Store Connect build number for a marketing version.

Options:
  --version X.Y.Z    Marketing version to scope to. Default: the most recent git tag
  --bundle-id ID     App bundle ID. Default: read from ios/Runner.xcodeproj
  -h, --help         Show this help.

Required environment variables:
  APP_STORE_CONNECT_KEY_ID       API key ID
  APP_STORE_CONNECT_ISSUER_ID    API issuer ID

The private key is read from APP_STORE_CONNECT_PRIVATE_KEY, or from
~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8

See docs/ios-release.md for how to create the key.
USAGE
}

VERSION=""
BUNDLE_ID=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="${2:?--version needs a value}"; shift 2 ;;
        --bundle-id) BUNDLE_ID="${2:?--bundle-id needs a value}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'" >&2; echo >&2; usage >&2; exit 2 ;;
    esac
done

asc_check_setup

if [[ -z "${VERSION}" ]]; then
    # Same source as the Makefile: the most recent tag, not pubspec.yaml, which carries
    # no version field precisely so the two cannot disagree.
    VERSION="$(git -C "${REPO_ROOT}" describe --tags --abbrev=0 2>/dev/null | sed -E 's/^v//')"
    [[ -n "${VERSION}" ]] || asc_die \
        "no git tag found to derive the app version from." \
        "Fetch tags with 'git fetch --tags', or pass --version X.Y.Z."
fi

BUNDLE_ID="${BUNDLE_ID:-$(asc_read_bundle_id "${REPO_ROOT}")}"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

asc_authenticate "${WORK_DIR}"
APP_ID="$(asc_app_id "${BUNDLE_ID}")"

# Scope to this marketing version: build numbers only need to be unique within one.
HIGHEST="$(asc_get \
    "${ASC_API}/builds?filter%5Bapp%5D=${APP_ID}&filter%5BpreReleaseVersion.version%5D=${VERSION}&limit=200" \
    | jq -r '[.data[]?.attributes.version | select(. != null) | tonumber?] | max // 0')"

NEXT=$((HIGHEST + 1))
if [[ "${HIGHEST}" == "0" ]]; then
    echo "No builds yet for ${BUNDLE_ID} ${VERSION}; starting at ${NEXT}." >&2
else
    echo "Highest existing build for ${BUNDLE_ID} ${VERSION} is ${HIGHEST}; next is ${NEXT}." >&2
fi
echo "${NEXT}"

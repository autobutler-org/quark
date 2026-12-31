#! /usr/bin/env bash

# Sets "What to Test" on a TestFlight build. altool cannot send notes with an upload, so
# this waits for App Store Connect to list the build and adds them to it.
# cspell:ignore Bversion

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=scripts/ios-asc-auth.bash
source "${SCRIPT_DIR}/ios-asc-auth.bash"

usage() {
    cat <<'USAGE'
Usage: scripts/ios-testflight-notes.bash --version X.Y.Z --build-number N --notes-file PATH
                                         [--poll-seconds N] [--poll-interval N]

Sets the "What to Test" notes of an uploaded iOS build, replacing any it has.

Options:
  --version X.Y.Z     The build's marketing version.
  --build-number N    The build's number within that version.
  --notes-file PATH   Plain text notes, at most 4000 characters. An empty file means no
                      notes, and nothing is changed.
  --poll-seconds N    How long to wait for the build to appear. Default: 2700
  --poll-interval N   Seconds between checks. Default: 30
  -h, --help          Show this help.

Required environment variables:
  APP_STORE_CONNECT_KEY_ID       API key ID
  APP_STORE_CONNECT_ISSUER_ID    API issuer ID

The private key is read from APP_STORE_CONNECT_PRIVATE_KEY, or from
~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8

See docs/ios-release.md for how to create the key.
USAGE
}

VERSION=""
BUILD_NUMBER=""
NOTES_FILE=""
POLL_SECONDS=2700
POLL_INTERVAL=30
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="${2:?--version needs a value}"; shift 2 ;;
        --build-number) BUILD_NUMBER="${2:?--build-number needs a value}"; shift 2 ;;
        --notes-file) NOTES_FILE="${2:?--notes-file needs a path}"; shift 2 ;;
        --poll-seconds) POLL_SECONDS="${2:?--poll-seconds needs a number}"; shift 2 ;;
        --poll-interval) POLL_INTERVAL="${2:?--poll-interval needs a number}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'" >&2; echo >&2; usage >&2; exit 2 ;;
    esac
done
[[ -n "${VERSION}" && -n "${BUILD_NUMBER}" && -n "${NOTES_FILE}" ]] || { usage >&2; exit 2; }
asc_check_setup

[[ -r "${NOTES_FILE}" ]] || asc_die "'${NOTES_FILE}' does not exist."
NOTES="$(<"${NOTES_FILE}")"
if [[ -z "${NOTES}" ]]; then
    echo "No notes for ${VERSION} (${BUILD_NUMBER}); leaving TestFlight as it is." >&2
    exit 0
fi
notes_length="$(jq -rn --arg notes "${NOTES}" '$notes | length')"
[[ "${notes_length}" -le 4000 ]] || asc_die \
    "the notes are ${notes_length} characters; TestFlight takes at most 4000." \
    "scripts/store-release-notes.bash --max-chars 4000 shortens a GitHub release's notes."

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

BUNDLE_ID="$(asc_read_bundle_id "${REPO_ROOT}")"
asc_authenticate "${WORK_DIR}"
APP_ID="$(asc_app_id "${BUNDLE_ID}")"

# The Mac app shares this record, so its builds can carry the same version and number.
BUILDS="${ASC_API}/builds?filter%5Bapp%5D=${APP_ID}&filter%5Bversion%5D=${BUILD_NUMBER}"
BUILDS+="&filter%5BpreReleaseVersion.version%5D=${VERSION}&filter%5BpreReleaseVersion.platform%5D=IOS"

echo "Waiting for ${VERSION} (${BUILD_NUMBER}) to appear in App Store Connect..." >&2
deadline=$((SECONDS + POLL_SECONDS))
while true; do
    asc_api_raw GET "${BUILDS}"
    BUILD_ID=""
    case "${ASC_HTTP_STATUS}" in
        200) BUILD_ID="$(jq -r '.data[0].id // empty' <<<"${ASC_HTTP_BODY}")" ;;
        000|429|5??) echo "App Store Connect returned ${ASC_HTTP_STATUS}; trying again." >&2 ;;
        *) asc_die_api_error ;;
    esac
    [[ -z "${BUILD_ID}" ]] || break
    [[ "${SECONDS}" -lt "${deadline}" ]] || asc_die \
        "${VERSION} (${BUILD_NUMBER}) did not appear in App Store Connect within ${POLL_SECONDS}s." \
        "Check TestFlight for a processing problem, then run this again."
    sleep "${POLL_INTERVAL}"
    # A token lives 15 minutes, and processing can take longer than that.
    asc_authenticate "${WORK_DIR}"
done

LOCALIZATION_ID="$(asc_get "${ASC_API}/builds/${BUILD_ID}/betaBuildLocalizations" \
    | jq -r 'first(.data[] | select(.attributes.locale == "en-US") | .id) // empty')"
if [[ -n "${LOCALIZATION_ID}" ]]; then
    METHOD=PATCH
    URL="${ASC_API}/betaBuildLocalizations/${LOCALIZATION_ID}"
    DATA="$(jq -cn --arg id "${LOCALIZATION_ID}" --arg notes "${NOTES}" \
        '{data:{type:"betaBuildLocalizations", id:$id, attributes:{whatsNew:$notes}}}')"
else
    METHOD=POST
    URL="${ASC_API}/betaBuildLocalizations"
    DATA="$(jq -cn --arg build "${BUILD_ID}" --arg notes "${NOTES}" \
        '{data:{type:"betaBuildLocalizations", attributes:{locale:"en-US", whatsNew:$notes},
            relationships:{build:{data:{type:"builds", id:$build}}}}}')"
fi
asc_api_raw "${METHOD}" "${URL}" -H 'Content-Type: application/json' --data "${DATA}"
[[ "${ASC_HTTP_STATUS}" == 2* ]] || asc_die_api_error

echo "Added the notes to TestFlight build ${VERSION} (${BUILD_NUMBER})." >&2

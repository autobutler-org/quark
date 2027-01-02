#! /usr/bin/env bash

# Uploads an Android App Bundle to Google Play via the Play Developer API v3.
#
# The API works in "edits": open one, upload into it, point one or more tracks at the
# uploaded versionCode, then commit. Nothing is visible to testers until the commit, and an
# uncommitted edit expires on its own -- but this script abandons it explicitly on any
# failure, so a retry is never blocked by a half-finished one.
#
# Authenticates as a service account with a self-signed JWT via scripts/android-play-auth.bash,
# so there is no dependency on gcloud or fastlane on the machine running it.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=scripts/android-play-auth.bash
source "${SCRIPT_DIR}/android-play-auth.bash"

API="${PLAY_DEFAULT_API}"
UPLOAD_API="${PLAY_DEFAULT_UPLOAD_API}"

usage() {
    cat <<'USAGE'
Usage: scripts/android-publish.bash [--aab PATH | --version-code N] [--track NAMES]
                                    [--notes-file PATH] [--dry-run]

Releases an Android App Bundle on one or more Google Play tracks.

Options:
  --aab PATH         The .aab to upload. Default: newest in build/android-release
  --version-code N   Release a bundle Play already has instead of uploading one.
  --track NAMES      Play tracks to release on, separated by commas. Default: internal
                     Any of: internal, alpha (closed testing), beta (open testing),
                     production
  --notes-file PATH  Plain text release notes, at most 500 characters. An empty file
                     means no notes.
  --dry-run          Stage the release, then abandon the edit instead of committing.
                     Nothing reaches testers. Proves credentials and the bundle are
                     acceptable.
  -h, --help         Show this help.

Google reviews every track but internal. While it is reviewing an earlier release, a
release to those tracks is left out rather than cancelling that review: --version-code
skips it, and an upload fails, having published nothing.

Credentials:
  The service account JSON is read from GOOGLE_PLAY_SERVICE_ACCOUNT_JSON, or from
  ~/.config/quark/play-service-account.json

  The service account needs the "Release manager" permission on the app in the Play
  Console, and the Play Developer API must be enabled on its Google Cloud project.

See docs/android-release.md for how to create it.
USAGE
}

AAB=""
VERSION_CODE=""
TRACK="internal"
NOTES_FILE=""
DRY_RUN=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --aab) AAB="${2:?--aab needs a path}"; shift 2 ;;
        --version-code) VERSION_CODE="${2:?--version-code needs a number}"; shift 2 ;;
        --track) TRACK="${2:?--track needs a name}"; shift 2 ;;
        --notes-file) NOTES_FILE="${2:?--notes-file needs a path}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'" >&2; echo >&2; usage >&2; exit 2 ;;
    esac
done

for tool in openssl curl jq unzip; do
    command -v "${tool}" >/dev/null 2>&1 || play_die "'${tool}' is required but not installed."
done

TRACK="${TRACK// /}"
[[ -n "${TRACK}" ]] || play_die "--track names no track." "Use any of: internal, alpha, beta, production."
IFS=, read -ra TRACKS <<<"${TRACK}"
for track in "${TRACKS[@]}"; do
    case "${track}" in
        internal|alpha|beta|production) ;;
        *) play_die "unknown track '${track}'." "Use any of: internal, alpha, beta, production." ;;
    esac
done

NOTES=""
if [[ -n "${NOTES_FILE}" ]]; then
    [[ -f "${NOTES_FILE}" ]] || play_die "'${NOTES_FILE}' does not exist."
    NOTES="$(<"${NOTES_FILE}")"
    # jq counts characters whatever the locale; bash counts bytes in the C locale.
    notes_length="$(jq -rn --arg notes "${NOTES}" '$notes | length')"
    [[ "${notes_length}" -le 500 ]] || play_die \
        "the release notes are ${notes_length} characters; Google Play takes at most 500." \
        "scripts/store-release-notes.bash --max-chars 500 shortens a GitHub release's notes."
fi

if [[ -n "${VERSION_CODE}" ]]; then
    [[ -z "${AAB}" ]] || play_die "--aab and --version-code cannot be used together."
    [[ "${VERSION_CODE}" =~ ^[0-9]+$ ]] || play_die \
        "'${VERSION_CODE}' is not a versionCode." "It is a whole number, for example 7803 for v0.78.3."
else
    # build/android-release is where the build target copies the finished AAB under its
    # published name. Gradle's own output directory is deliberately not used: it accumulates
    # bundles across builds, so the newest file there can be a previous version's.
    if [[ -z "${AAB}" ]]; then
        AAB="$(ls -t "${REPO_ROOT}"/build/android-release/*.aab 2>/dev/null | head -1 || true)"
        [[ -n "${AAB}" ]] || play_die \
            "no AAB found in build/android-release." \
            "Run 'make build/frontend/android/aab' first, or pass --aab PATH."
    fi
    [[ -f "${AAB}" ]] || play_die "'${AAB}' does not exist."

    # Refuse to upload a debug build. `make build/frontend/android/aab` already checks this,
    # but publish can be run on its own against whatever is lying in the output directory.
    if unzip -l "${AAB}" | grep -q "kernel_blob.bin"; then
        play_die "'${AAB}' is a DEBUG build (contains flutter_assets/kernel_blob.bin)." \
            "It would install from Play and then refuse to launch." \
            "Rebuild with 'make build/frontend/android/aab'."
    fi

    if ! page_err="$("${SCRIPT_DIR}/check-android-page-size.bash" "${AAB}" 2>&1)"; then
        play_die "'${AAB}' failed the 16 KB memory page size check:" \
            "${page_err}" \
            "Rebuild with 'make build/frontend/android/aab'."
    fi
fi

PACKAGE_NAME="$(play_read_package_name "${REPO_ROOT}")"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

play_authenticate "${WORK_DIR}"

EDIT_ID="$(play_api POST "${API}/applications/${PACKAGE_NAME}/edits" "opening an edit" "${PACKAGE_NAME}" \
    -H 'Content-Length: 0' | jq -r '.id')"
[[ -n "${EDIT_ID}" && "${EDIT_ID}" != "null" ]] || play_die "the Play API returned no edit ID."

# An abandoned edit leaves the app untouched. Without this, a failure mid-upload leaves a
# dangling edit that has to time out before the next attempt can be reasoned about.
abandon_edit() {
    curl -sS -o /dev/null -X DELETE \
        -H "Authorization: Bearer ${PLAY_ACCESS_TOKEN}" \
        "${API}/applications/${PACKAGE_NAME}/edits/${EDIT_ID}" 2>/dev/null || true
}
trap 'abandon_edit; rm -rf "${WORK_DIR}"' EXIT

if [[ -n "${AAB}" ]]; then
    echo "Uploading $(basename "${AAB}") ($(du -h "${AAB}" | cut -f1)) to ${PACKAGE_NAME}..." >&2

    VERSION_CODE="$(play_api POST \
        "${UPLOAD_API}/applications/${PACKAGE_NAME}/edits/${EDIT_ID}/bundles?uploadType=media" \
        "uploading the bundle" \
        "${PACKAGE_NAME}" \
        -H 'Content-Type: application/octet-stream' \
        --data-binary "@${AAB}" | jq -r '.versionCode')"
    [[ -n "${VERSION_CODE}" && "${VERSION_CODE}" != "null" ]] || play_die "the upload returned no versionCode."
fi

# status "completed" releases to the track's testers on commit. There is deliberately no
# "draft" handling: Play forces draft only on an app that has never published a release,
# and Quark's first release is created by hand in the Play Console -- Play requires an AAB
# uploaded there for a new app. By the time this script runs, the app is not a draft app.
for track in "${TRACKS[@]}"; do
    play_api PUT "${API}/applications/${PACKAGE_NAME}/edits/${EDIT_ID}/tracks/${track}" \
        "assigning the ${track} track" \
        "${PACKAGE_NAME}" \
        -H 'Content-Type: application/json' \
        --data "$(jq -cn --arg track "${track}" --arg code "${VERSION_CODE}" --arg notes "${NOTES}" \
            '{track:$track, releases:[{versionCodes:[$code], status:"completed"}
                + if $notes == "" then {} else {releaseNotes:[{language:"en-US", text:$notes}]} end]}')" >/dev/null
done

if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "Dry run: versionCode ${VERSION_CODE} staged on '${TRACK}'." >&2
    echo "Abandoning the edit; nothing was published." >&2
    exit 0
fi

# Without this parameter, committing cancels a review in progress, so tagging often would
# keep closed and open testing from ever clearing one.
COMMIT_URL="${API}/applications/${PACKAGE_NAME}/edits/${EDIT_ID}:commit"
NEXT="it appears for testers after Play finishes processing (usually minutes)."
if [[ "${TRACK}" != "internal" ]]; then
    COMMIT_URL+="?changesInReviewBehavior=ERROR_IF_IN_REVIEW"
    NEXT="Google reviews it for every track but internal before testers get it."
fi
play_api_raw POST "${COMMIT_URL}" -H 'Content-Length: 0'
if [[ "${PLAY_HTTP_STATUS}" == 400 ]] && jq -e \
    'any(.error.details[]?; .reason == "CHANGES_ALREADY_IN_REVIEW")' <<<"${PLAY_HTTP_BODY}" >/dev/null 2>&1; then
    # The exit trap abandons the edit on both paths.
    [[ -z "${AAB}" ]] || play_die \
        "Google is still reviewing an earlier release. Nothing was published." \
        "Upload to the internal track, which needs no review, and promote it later:" \
        "  make publish/frontend/android ANDROID_TRACK=internal" \
        "  make publish/frontend/android ANDROID_TRACK=${TRACK} ANDROID_PUBLISH_VERSION_CODE=${VERSION_CODE}"
    echo "Skipped '${TRACK}' for versionCode ${VERSION_CODE}: Google is still reviewing an earlier release." >&2
    exit 0
fi
if [[ "${PLAY_HTTP_STATUS}" != 2* ]]; then
    play_report_api_error "${PLAY_HTTP_STATUS}" "${PLAY_HTTP_BODY}" "committing the edit" "${PACKAGE_NAME}"
    exit 1
fi

# Committed: there is no edit left to abandon, and calling DELETE on it would report an
# error on the way out of a successful run.
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "Published versionCode ${VERSION_CODE} to '${TRACK}' for ${PACKAGE_NAME}." >&2
echo "Next: ${NEXT}" >&2

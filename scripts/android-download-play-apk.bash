#! /usr/bin/env bash

# Downloads Google Play's generated universal APK for a published versionCode,
# verifies its signing certificate matches Play's deployment certificate, and
# writes the Obtainium-matchable APK plus its SHA-256 checksum file.
#
# Direct-distribution APKs must come from Google Play rather than Gradle's local
# `flutter build apk` output: Play App Signing strips the upload key and re-signs
# with Google's app signing key, so only the Play-generated universal APK shares
# a signing lineage with Play Store installs.
#
# Authenticates as a service account via scripts/android-play-auth.bash.
# cspell:words apksigner jarfile printcert

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=scripts/android-play-auth.bash
source "${SCRIPT_DIR}/android-play-auth.bash"

usage() {
    cat <<'USAGE'
Usage: scripts/android-download-play-apk.bash [OPTIONS]

Downloads Google Play's generated universal APK for a versionCode, verifies its
signing certificate fingerprint, and writes:
  <out-dir>/quark-v<version>-universal.apk
  <out-dir>/quark-v<version>-universal.apk.sha256
  <out-dir>/SHA256SUMS         (the same checksum line)

Options:
  --version VER                Release version (e.g. 0.36.0 or v0.36.0).
                               Default: derived from latest git tag.
  --version-code N             Android versionCode on Play.
                               Default: derived from --version (major*10000+minor*100+patch).
  --out-dir DIR                Output directory.
                               Default: build/android-play-release
  --api-base URL               Play Developer API v3 base URL.
                               Default: https://androidpublisher.googleapis.com/androidpublisher/v3
  --expected-cert-sha256 FP    Expected APK signing certificate SHA-256 fingerprint.
                               Default: Play deployment certificate SHA-256.
                               Pass "" to skip fingerprint verification.
  --poll-seconds N             Max seconds to poll Play while it processes the bundle.
                               Default: 300 (0 checks once without sleeping).
  --poll-interval N            Seconds between poll attempts. Default: 5.
  --dry-run                    Authenticate and confirm the universal APK is listed on
                               Play without downloading or writing output files.
  -h, --help                   Show this help.

Credentials:
  The service account JSON is read from GOOGLE_PLAY_SERVICE_ACCOUNT_JSON, or from
  ~/.config/quark/play-service-account.json
  Override the OAuth2 token endpoint with GOOGLE_PLAY_TOKEN_URL (for testing).

See docs/android-release.md for signing lineage details.
USAGE
}

VERSION=""
VERSION_CODE=""
OUT_DIR="${REPO_ROOT}/build/android-play-release"
API_BASE="${PLAY_DEFAULT_API}"
EXPECTED_CERT_SHA256="${PLAY_DEPLOYMENT_CERT_SHA256}"
POLL_SECONDS=300
POLL_INTERVAL="${PLAY_POLL_INTERVAL:-5}"
DRY_RUN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="${2:?--version needs a value}"; shift 2 ;;
        --version-code) VERSION_CODE="${2:?--version-code needs a value}"; shift 2 ;;
        --out-dir) OUT_DIR="${2:?--out-dir needs a directory}"; shift 2 ;;
        --api-base) API_BASE="${2:?--api-base needs a URL}"; shift 2 ;;
        --expected-cert-sha256) EXPECTED_CERT_SHA256="${2-}"; shift 2 ;;
        --poll-seconds) POLL_SECONDS="${2:?--poll-seconds needs a number}"; shift 2 ;;
        --poll-interval) POLL_INTERVAL="${2:?--poll-interval needs a number}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'" >&2; echo >&2; usage >&2; exit 2 ;;
    esac
done

for tool in openssl curl jq; do
    command -v "${tool}" >/dev/null 2>&1 || play_die "'${tool}' is required but not installed."
done

if [[ -z "${VERSION}" ]]; then
    VERSION="$(git -C "${REPO_ROOT}" describe --tags --abbrev=0 2>/dev/null | sed -E 's/^v//' || true)"
    [[ -n "${VERSION}" ]] || play_die \
        "no version specified and no git tag found." \
        "Pass --version X.Y.Z explicitly, or run 'git fetch --tags'."
fi
VERSION="${VERSION#v}"

if [[ -z "${VERSION_CODE}" ]]; then
    VERSION_CODE="$(printf '%s' "${VERSION}" | awk -F. '{printf "%d", ($1*10000)+($2*100)+$3}')"
fi

if ! printf '%s' "${VERSION_CODE}" | grep -qE '^[1-9][0-9]*$'; then
    play_die "invalid --version-code '${VERSION_CODE}' (expected a positive integer)."
fi
if ! printf '%s' "${POLL_SECONDS}" | grep -qE '^[0-9]+$'; then
    play_die "invalid --poll-seconds '${POLL_SECONDS}' (expected a non-negative integer)."
fi

API_BASE="${API_BASE%/}"

normalize_sha256() {
    printf '%s' "$1" | tr -d ':[:space:]' | tr '[:lower:]' '[:upper:]'
}

format_sha256() {
    printf '%s' "$1" | sed 's/../&:/g; s/:$//'
}

EXPECTED_CERT_NORM=""
if [[ -n "${EXPECTED_CERT_SHA256}" ]]; then
    EXPECTED_CERT_NORM="$(normalize_sha256 "${EXPECTED_CERT_SHA256}")"
    if ! printf '%s' "${EXPECTED_CERT_NORM}" | grep -qE '^[0-9A-F]{64}$'; then
        play_die "invalid --expected-cert-sha256 '${EXPECTED_CERT_SHA256}' (expected a 64-hex SHA-256 fingerprint)."
    fi
fi

find_apksigner() {
    if command -v apksigner >/dev/null 2>&1; then
        command -v apksigner
        return 0
    fi
    local sdk
    for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do
        if [[ -n "${sdk}" && -d "${sdk}/build-tools" ]]; then
            local found
            found="$(ls -1 "${sdk}"/build-tools/*/apksigner 2>/dev/null | sort | tail -1 || true)"
            if [[ -n "${found}" && -x "${found}" ]]; then
                printf '%s' "${found}"
                return 0
            fi
        fi
    done
    return 1
}

verify_apk_cert() {
    local apk_path="$1" expected_norm="$2" expected_display="$3" work_dir="$4"
    local cert_out="${work_dir}/cert-verify.txt"
    local tool_used=""
    local raw_digests=""
    local apksigner_bin=""

    if apksigner_bin="$(find_apksigner 2>/dev/null)"; then
        tool_used="apksigner"
        if ! "${apksigner_bin}" verify --print-certs "${apk_path}" >"${cert_out}" 2>&1; then
            play_die "apksigner verification failed for '${apk_path}'." \
                "$(sed 's/^/    /' "${cert_out}")"
        fi
        raw_digests="$(sed -nE 's/.*SHA-256 digest:[[:space:]]*([0-9a-fA-F:]+).*/\1/p' "${cert_out}")"
    elif command -v keytool >/dev/null 2>&1; then
        tool_used="keytool"
        if ! keytool -printcert -jarfile "${apk_path}" >"${cert_out}" 2>&1; then
            play_die "keytool failed to read signing certificate from '${apk_path}'." \
                "$(sed 's/^/    /' "${cert_out}")"
        fi
        if grep -qi 'Not a signed jar file' "${cert_out}"; then
            play_die "'${apk_path}' is not signed (keytool reported 'Not a signed jar file')."
        fi
        raw_digests="$(sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9a-fA-F:]+).*/\1/p' "${cert_out}")"
    else
        echo "Warning: neither apksigner nor keytool is installed; skipping APK signing certificate verification." >&2
        return 0
    fi

    if [[ -z "${raw_digests}" ]]; then
        play_die "${tool_used} did not report any SHA-256 signing certificate fingerprint for '${apk_path}'." \
            "$(sed 's/^/    /' "${cert_out}")"
    fi

    local matched=0
    local found_formatted=""
    local digest norm fmt
    while IFS= read -r digest; do
        [[ -n "${digest}" ]] || continue
        norm="$(normalize_sha256 "${digest}")"
        fmt="$(format_sha256 "${norm}")"
        if [[ -n "${found_formatted}" ]]; then
            found_formatted="${found_formatted}, ${fmt}"
        else
            found_formatted="${fmt}"
        fi
        if [[ "${norm}" == "${expected_norm}" ]]; then
            matched=1
        fi
    done <<< "${raw_digests}"

    if [[ "${matched}" -ne 1 ]]; then
        play_die "downloaded APK signing certificate does not match expected Play deployment certificate." \
            "Expected: ${expected_display}" \
            "Found:    ${found_formatted}" \
            "Refusing to write output: an upload-key or mismatched APK cannot upgrade Play installs."
    fi

    echo "Verified APK signing certificate via ${tool_used}: ${expected_display}" >&2
}

compute_sha256() {
    local file_path="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "${file_path}" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "${file_path}" | awk '{print $1}'
    else
        play_die "neither 'sha256sum' nor 'shasum' is installed."
    fi
}

extract_universal_download_id() {
    local body="$1" expected_norm="$2"
    printf '%s' "${body}" | jq -r --arg expected "${expected_norm}" '
        (.generatedApks // []) as $apks
        | (
            if $expected != "" then
                [ $apks[]
                  | select((.certificateSha256Fingerprint // "" | gsub("[:[:space:]]"; "") | ascii_upcase) == $expected)
                  | .generatedUniversalApk.downloadId // empty
                ][0]
            else
                null
            end
          )
          // [ $apks[] | .generatedUniversalApk.downloadId // empty ][0]
          // empty
    ' 2>/dev/null || true
}

PACKAGE_NAME="$(play_read_package_name "${REPO_ROOT}")"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

play_authenticate "${WORK_DIR}"

LIST_URL="${API_BASE}/applications/${PACKAGE_NAME}/generatedApks/${VERSION_CODE}"
DEADLINE=$(( $(date +%s) + POLL_SECONDS ))
DOWNLOAD_ID=""
LAST_REASON=""
ATTEMPT=0

echo "Polling Google Play for universal APK of ${PACKAGE_NAME} versionCode ${VERSION_CODE} (timeout: ${POLL_SECONDS}s)..." >&2

while true; do
    ATTEMPT=$((ATTEMPT + 1))
    play_api_raw GET "${LIST_URL}"

    if [[ "${PLAY_HTTP_STATUS}" == 2* ]]; then
        if ! printf '%s' "${PLAY_HTTP_BODY}" | jq -e . >/dev/null 2>&1; then
            play_die "Play API returned non-JSON response while listing generated APKs." \
                "${PLAY_HTTP_BODY}"
        fi
        DOWNLOAD_ID="$(extract_universal_download_id "${PLAY_HTTP_BODY}" "${EXPECTED_CERT_NORM}")"
        if [[ -n "${DOWNLOAD_ID}" ]]; then
            break
        fi
        LAST_REASON="HTTP ${PLAY_HTTP_STATUS}: generatedUniversalApk not present yet (attempt ${ATTEMPT})."
    elif [[ "${PLAY_HTTP_STATUS}" == "404" || "${PLAY_HTTP_STATUS}" == "429" || "${PLAY_HTTP_STATUS}" == 5* ]]; then
        detail="$(printf '%s' "${PLAY_HTTP_BODY}" | jq -r '.error.message // empty' 2>/dev/null || true)"
        [[ -n "${detail}" ]] || detail="${PLAY_HTTP_BODY}"
        LAST_REASON="HTTP ${PLAY_HTTP_STATUS}: ${detail}"
    else
        play_report_api_error "${PLAY_HTTP_STATUS}" "${PLAY_HTTP_BODY}" "listing generated APKs" "${PACKAGE_NAME}"
        exit 1
    fi

    now="$(date +%s)"
    if [[ "${now}" -ge "${DEADLINE}" ]]; then
        break
    fi

    echo "  Waiting for Play to finish generating universal APK (${LAST_REASON})..." >&2
    sleep "${POLL_INTERVAL}"
done

if [[ -z "${DOWNLOAD_ID}" ]]; then
    play_die "timed out after ${POLL_SECONDS}s waiting for Play-generated universal APK for ${PACKAGE_NAME} versionCode ${VERSION_CODE}." \
        "${LAST_REASON}"
fi

APK_FILENAME="quark-v${VERSION}-universal.apk"
SHA_FILENAME="${APK_FILENAME}.sha256"

if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "Dry run: universal APK ready for ${PACKAGE_NAME} versionCode ${VERSION_CODE} (downloadId=${DOWNLOAD_ID})." >&2
    echo "Would write:" >&2
    echo "  ${OUT_DIR}/${APK_FILENAME}" >&2
    echo "  ${OUT_DIR}/${SHA_FILENAME}" >&2
    echo "  ${OUT_DIR}/SHA256SUMS" >&2
    exit 0
fi

ENCODED_DOWNLOAD_ID="$(jq -rn --arg id "${DOWNLOAD_ID}" '$id | @uri')"
DOWNLOAD_URL="${API_BASE}/applications/${PACKAGE_NAME}/generatedApks/${VERSION_CODE}/downloads/${ENCODED_DOWNLOAD_ID}:download?alt=media"
TMP_APK="${WORK_DIR}/${APK_FILENAME}"

echo "Downloading universal APK (downloadId=${DOWNLOAD_ID})..." >&2
DOWNLOAD_STATUS="$(curl -sS -L -w '%{http_code}' \
    -H "Authorization: Bearer ${PLAY_ACCESS_TOKEN}" \
    -o "${TMP_APK}" \
    "${DOWNLOAD_URL}")"

if [[ "${DOWNLOAD_STATUS}" != 2* ]]; then
    err_body="$(cat "${TMP_APK}" 2>/dev/null || true)"
    play_report_api_error "${DOWNLOAD_STATUS}" "${err_body}" "downloading universal APK" "${PACKAGE_NAME}"
    exit 1
fi

[[ -s "${TMP_APK}" ]] || play_die "Play returned an empty APK for downloadId '${DOWNLOAD_ID}'."

if [[ -n "${EXPECTED_CERT_NORM}" ]]; then
    verify_apk_cert "${TMP_APK}" "${EXPECTED_CERT_NORM}" "$(format_sha256 "${EXPECTED_CERT_NORM}")" "${WORK_DIR}"
fi

DIGEST="$(compute_sha256 "${TMP_APK}")"
[[ -n "${DIGEST}" ]] || play_die "could not compute SHA-256 checksum for '${APK_FILENAME}'."

mkdir -p "${OUT_DIR}"
mv "${TMP_APK}" "${OUT_DIR}/${APK_FILENAME}"
printf '%s  %s\n' "${DIGEST}" "${APK_FILENAME}" | tee "${OUT_DIR}/${SHA_FILENAME}" > "${OUT_DIR}/SHA256SUMS"

echo "Wrote ${OUT_DIR}/${APK_FILENAME}" >&2
echo "Wrote ${OUT_DIR}/${SHA_FILENAME} and ${OUT_DIR}/SHA256SUMS (${DIGEST})" >&2

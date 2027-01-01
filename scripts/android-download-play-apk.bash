#! /usr/bin/env bash

# Downloads Google Play's generated universal APK for a published versionCode,
# verifies its signing certificate matches Play's deployment certificate, checks
# that Play's automatic protection (com.pairip) is absent and the media
# notification drawables are kept, and writes the Obtainium-matchable versioned
# APK, a stable versionless APK alias, and their SHA-256 checksum files.
#
# Direct-distribution APKs must come from Google Play rather than Gradle's local
# `flutter build apk` output: Play App Signing strips the upload key and re-signs
# with Google's app signing key, so only the Play-generated universal APK shares
# a signing lineage with Play Store installs.
#
# Authenticates as a service account via scripts/android-play-auth.bash.
# cspell:words apksigner drawables findall fullmatch jarfile libpairipcore licensecheck namelist pairip printcert

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=scripts/android-play-auth.bash
source "${SCRIPT_DIR}/android-play-auth.bash"

usage() {
    cat <<'USAGE'
Usage: scripts/android-download-play-apk.bash [OPTIONS]

Downloads Google Play's generated universal APK for a versionCode, verifies its
signing certificate fingerprint and that Play's automatic protection
(com.pairip) is absent, and writes:
  <out-dir>/quark-v<version>-universal.apk
  <out-dir>/quark-v<version>-universal.apk.sha256
  <out-dir>/quark-android-universal.apk
  <out-dir>/quark-android-universal.apk.sha256
  <out-dir>/SHA256SUMS         (checksum lines for both APKs)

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

for tool in openssl curl jq python3; do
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

EXPECTED_CERT_NORM=""
if [[ -n "${EXPECTED_CERT_SHA256}" ]]; then
    EXPECTED_CERT_NORM="$(play_normalize_sha256 "${EXPECTED_CERT_SHA256}")"
    if ! printf '%s' "${EXPECTED_CERT_NORM}" | grep -qE '^[0-9A-F]{64}$'; then
        play_die "invalid --expected-cert-sha256 '${EXPECTED_CERT_SHA256}' (expected a 64-hex SHA-256 fingerprint)."
    fi
fi

# Google Play's "Automatic protection" wraps generated APKs in com.pairip and
# injects com.android.vending.CHECK_LICENSE, causing sideloaded and Obtainium
# installs to refuse to launch outside Google Play (#6019). AndroidManifest.xml
# inside an APK is compiled binary XML whose string pool is UTF-16LE (or UTF-8),
# so plain byte grep misses it.
verify_apk_no_pairip() {
    local apk_path="$1" work_dir="$2"
    local pairip_out="${work_dir}/pairip-verify.txt"
    local rc=0

    python3 - "${apk_path}" >"${pairip_out}" 2>&1 <<'PY' || rc=$?
import re
import sys
import zipfile

apk_path = sys.argv[1]
pattern = re.compile(
    r"com\.pairip(?:\.[A-Za-z0-9_$]+)*|com\.android\.vending\.CHECK_LICENSE"
)
hits = set()

try:
    with zipfile.ZipFile(apk_path) as zf:
        names = zf.namelist()
        if "AndroidManifest.xml" not in names:
            print("missing AndroidManifest.xml in APK archive")
            sys.exit(2)

        for name in names:
            if "pairip" in name.lower():
                hits.add(name)

        manifest = zf.read("AndroidManifest.xml")
        for decoded in (
            manifest.decode("utf-16-le", "ignore"),
            manifest[1:].decode("utf-16-le", "ignore"),
            manifest.decode("utf-8", "ignore"),
        ):
            for match in pattern.findall(decoded):
                hits.add(match)

        for name in names:
            if re.fullmatch(r"classes\d*\.dex", name):
                with zf.open(name) as dex_file:
                    tail = b""
                    while True:
                        chunk = dex_file.read(1024 * 1024)
                        if not chunk:
                            break
                        buf = tail + chunk
                        if b"com/pairip/" in buf or b"com.pairip." in buf:
                            hits.add(f"{name}: com.pairip")
                            break
                        tail = buf[-64:]
except zipfile.BadZipFile as exc:
    print(f"invalid APK zip archive: {exc}")
    sys.exit(2)

if hits:
    for item in sorted(hits):
        print(item)
    sys.exit(1)
PY

    if [[ "${rc}" -eq 0 ]]; then
        echo "Verified APK contains no Google Play automatic protection (com.pairip)." >&2
        return 0
    fi

    if [[ "${rc}" -eq 1 ]]; then
        local -a found_lines=()
        local hit
        while IFS= read -r hit; do
            [[ -n "${hit}" ]] && found_lines+=("  ${hit}")
        done < "${pairip_out}"
        play_die "downloaded APK contains Google Play's automatic protection / license check (com.pairip)." \
            "Found in APK:" \
            "${found_lines[@]}" \
            "Refusing to write output: an APK carrying com.pairip refuses to run outside Google Play," \
            "blocking Obtainium and direct APK installs (#1602, #6019)." \
            "Turn off Automatic protection (Installer check) in Play Console under Protected with Play" \
            "(or App integrity), then upload a new bundle -- the setting only applies to bundles" \
            "processed after the change. See docs/android-release.md."
    fi

    play_die "failed to inspect '${apk_path}' for Google Play automatic protection." \
        "$(sed 's/^/    /' "${pairip_out}")"
}

# audio_service resolves its media notification small icon and transport action
# buttons dynamically by drawable name, so R8 resource shrinking strips them
# unless android/app/src/main/res/raw/keep.xml preserves @drawable/audio_service_*
# (#6000, #6006). Without the small icon, Android kills the app on song start.
verify_apk_media_notification_icons() {
    local apk_path="$1" work_dir="$2"
    local icons_out="${work_dir}/media-icons-verify.txt"
    local rc=0

    python3 - "${apk_path}" >"${icons_out}" 2>&1 <<'PY' || rc=$?
import re
import sys
import zipfile

apk_path = sys.argv[1]
required = {
    "audio_service_fast_forward",
    "audio_service_fast_rewind",
    "audio_service_pause",
    "audio_service_play_arrow",
    "audio_service_skip_next",
    "audio_service_skip_previous",
    "audio_service_stop",
}
entry_rx = re.compile(r"^res/drawable[^/]*/(audio_service_[a-z_]+)\.(?:png|webp|xml)$")
found = set()

try:
    with zipfile.ZipFile(apk_path) as zf:
        for name in zf.namelist():
            m = entry_rx.match(name)
            if m:
                found.add(m.group(1))
except zipfile.BadZipFile as exc:
    print(f"invalid APK zip archive: {exc}")
    sys.exit(2)

missing = sorted(required - found)
if missing:
    for icon in missing:
        print(icon)
    sys.exit(1)
PY

    if [[ "${rc}" -eq 0 ]]; then
        echo "Verified APK retains all audio_service media notification drawables." >&2
        return 0
    fi

    if [[ "${rc}" -eq 1 ]]; then
        local -a missing_lines=()
        local icon
        while IFS= read -r icon; do
            [[ -n "${icon}" ]] && missing_lines+=("  drawable/${icon}")
        done < "${icons_out}"
        play_die "downloaded APK is missing required media notification drawables:" \
            "${missing_lines[@]}" \
            "Refusing to write output: playing music crashes Android release builds when" \
            "audio_service notification icons are stripped (#6000, #6006)." \
            "Ensure android/app/src/main/res/raw/keep.xml keeps @drawable/audio_service_*," \
            "then build and upload a new bundle."
    fi

    play_die "failed to inspect '${apk_path}' for media notification drawables." \
        "$(sed 's/^/    /' "${icons_out}")"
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
ALIAS_APK_FILENAME="quark-android-universal.apk"
ALIAS_SHA_FILENAME="${ALIAS_APK_FILENAME}.sha256"

if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "Dry run: universal APK ready for ${PACKAGE_NAME} versionCode ${VERSION_CODE} (downloadId=${DOWNLOAD_ID})." >&2
    echo "Would write:" >&2
    echo "  ${OUT_DIR}/${APK_FILENAME}" >&2
    echo "  ${OUT_DIR}/${SHA_FILENAME}" >&2
    echo "  ${OUT_DIR}/${ALIAS_APK_FILENAME}" >&2
    echo "  ${OUT_DIR}/${ALIAS_SHA_FILENAME}" >&2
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
    play_verify_apk_cert "${TMP_APK}" "${EXPECTED_CERT_NORM}" "$(play_format_sha256 "${EXPECTED_CERT_NORM}")" "${WORK_DIR}" "downloaded APK"
fi

verify_apk_no_pairip "${TMP_APK}" "${WORK_DIR}"
verify_apk_media_notification_icons "${TMP_APK}" "${WORK_DIR}"

DIGEST="$(compute_sha256 "${TMP_APK}")"
[[ -n "${DIGEST}" ]] || play_die "could not compute SHA-256 checksum for '${APK_FILENAME}'."

mkdir -p "${OUT_DIR}"
mv "${TMP_APK}" "${OUT_DIR}/${APK_FILENAME}"
cp "${OUT_DIR}/${APK_FILENAME}" "${OUT_DIR}/${ALIAS_APK_FILENAME}"
printf '%s  %s\n' "${DIGEST}" "${APK_FILENAME}" > "${OUT_DIR}/${SHA_FILENAME}"
printf '%s  %s\n' "${DIGEST}" "${ALIAS_APK_FILENAME}" > "${OUT_DIR}/${ALIAS_SHA_FILENAME}"
cat "${OUT_DIR}/${SHA_FILENAME}" "${OUT_DIR}/${ALIAS_SHA_FILENAME}" > "${OUT_DIR}/SHA256SUMS"

echo "Wrote ${OUT_DIR}/${APK_FILENAME} and ${OUT_DIR}/${ALIAS_APK_FILENAME}" >&2
echo "Wrote ${OUT_DIR}/${SHA_FILENAME}, ${OUT_DIR}/${ALIAS_SHA_FILENAME}, and ${OUT_DIR}/SHA256SUMS (${DIGEST})" >&2

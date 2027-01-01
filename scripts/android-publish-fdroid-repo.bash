#! /usr/bin/env bash

# Stages an fdroidserver repository workspace for Quark's Play-signed universal
# Android APK, signs the repository index (index-v1.jar, index-v2.json, entry.jar)
# with a dedicated F-Droid repository keystore (or an ephemeral PKCS12 keystore
# under --local-only / --dry-run), verifies Play's APK signature is preserved,
# and uploads repo/ to DigitalOcean Spaces (with optional Azure Blob Storage
# mirror) uploading APKs and icons before the index files so F-Droid clients
# never observe a dangling index (#6053).
#
# cspell:words certreq CREAT dname fdopen fdroid fdroidrepos fdroidserver hardlinked jarfile keyalg keydname keypass keysize keystorepass makedirs noprompt PKCS printcert relpath repo_keyalias shutil storepass storetype TRUNC writelines WRONLY

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=scripts/android-play-auth.bash
source "${SCRIPT_DIR}/android-play-auth.bash"

usage() {
    cat <<'USAGE'
Usage: scripts/android-publish-fdroid-repo.bash [OPTIONS]

Builds and signs a static self-hosted F-Droid repository serving Quark's
Play-signed universal APK, preserving the single Play/Obtainium signing lineage.

Options:
  --apk PATH                   Path to Play-signed quark-v<version>-universal.apk.
                               Default: <apk-dir>/quark-v<version>-universal.apk
  --apk-dir DIR                Directory holding Play-signed release APK assets.
                               Default: build/android-play-release
  --version VER                Release version (e.g. 0.36.0 or v0.36.0).
                               Default: derived from --apk filename or latest git tag.
  --out-dir DIR                Staging directory for fdroidserver workspace.
                               Default: build/android-fdroid-repo
  --repo-url URL               Public HTTPS URL of the hosted F-Droid repo/ directory.
                               Default: https://quark.releases.autobutler.org/fdroid/repo
  --expected-cert-sha256 FP    Expected APK signing certificate SHA-256 fingerprint.
                               Default: Play deployment certificate SHA-256.
                               Pass "" to skip fingerprint verification.
  --local-only, --dry-run      Build and sign locally without uploading to Spaces or Azure.
                               Generates an ephemeral PKCS12 keystore when FDROID_REPO_*
                               signing variables are unset.
  -h, --help                   Show this help.

Environment variables (repository index signing):
  FDROID_REPO_KEYSTORE_BASE64    base64 of the F-Droid repository keystore (.p12 / .jks)
  FDROID_REPO_KEYSTORE_PASSWORD  password protecting the keystore
  FDROID_REPO_KEY_ALIAS          alias of the repository signing key inside it
  FDROID_REPO_KEY_PASSWORD       password protecting that key

Environment variables (cloud publishing, required unless --local-only / --dry-run):
  SPACES_ACCESS_KEY_ID           DigitalOcean Spaces access key (autobutler-quark-releases)
  SPACES_SECRET_ACCESS_KEY       DigitalOcean Spaces secret key
  AZURE_STORAGE_SAS_TOKEN        Optional SAS token for Azure Blob Storage bridge mirror

See docs/android-release.md for keystore generation and client onboarding links.
USAGE
}

APK_PATH=""
APK_DIR="${REPO_ROOT}/build/android-play-release"
VERSION=""
OUT_DIR="${REPO_ROOT}/build/android-fdroid-repo"
REPO_URL="https://quark.releases.autobutler.org/fdroid/repo"
EXPECTED_CERT_SHA256="${PLAY_DEPLOYMENT_CERT_SHA256}"
LOCAL_ONLY=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --apk) APK_PATH="${2:?--apk needs a path}"; shift 2 ;;
        --apk-dir) APK_DIR="${2:?--apk-dir needs a directory}"; shift 2 ;;
        --version) VERSION="${2:?--version needs a value}"; shift 2 ;;
        --out-dir) OUT_DIR="${2:?--out-dir needs a directory}"; shift 2 ;;
        --repo-url) REPO_URL="${2:?--repo-url needs a URL}"; shift 2 ;;
        --expected-cert-sha256) EXPECTED_CERT_SHA256="${2-}"; shift 2 ;;
        --local-only|--dry-run) LOCAL_ONLY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'" >&2; echo >&2; usage >&2; exit 2 ;;
    esac
done

for tool in keytool python3 jq; do
    command -v "${tool}" >/dev/null 2>&1 || play_die "'${tool}' is required but not installed."
done

REPO_URL="${REPO_URL%/}"
VERSION="${VERSION#v}"

EXPECTED_CERT_NORM=""
if [[ -n "${EXPECTED_CERT_SHA256}" ]]; then
    EXPECTED_CERT_NORM="$(play_normalize_sha256 "${EXPECTED_CERT_SHA256}")"
    if [[ ! "${EXPECTED_CERT_NORM}" =~ ^[0-9A-F]{64}$ ]]; then
        play_die "invalid --expected-cert-sha256 '${EXPECTED_CERT_SHA256}' (expected a 64-hex SHA-256 fingerprint)."
    fi
fi

if [[ -n "${APK_PATH}" ]]; then
    [[ -f "${APK_PATH}" && -s "${APK_PATH}" ]] || play_die \
        "no Play-signed universal APK found at '${APK_PATH}'." \
        "Run 'make download/frontend/android/play-apk' first, or pass a valid --apk PATH."
    if [[ -z "${VERSION}" ]]; then
        apk_base="$(basename "${APK_PATH}")"
        if [[ "${apk_base}" =~ ^quark-v([0-9]+\.[0-9]+\.[0-9]+)-universal\.apk$ ]]; then
            VERSION="${BASH_REMATCH[1]}"
        fi
    fi
else
    if [[ -n "${VERSION}" ]]; then
        APK_PATH="${APK_DIR}/quark-v${VERSION}-universal.apk"
    else
        APK_PATH="$(ls -t "${APK_DIR}"/quark-v*-universal.apk 2>/dev/null | head -1 || true)"
        if [[ -z "${APK_PATH}" ]]; then
            VERSION="$(git -C "${REPO_ROOT}" describe --tags --abbrev=0 2>/dev/null | sed -E 's/^v//' || true)"
            if [[ -n "${VERSION}" ]]; then
                APK_PATH="${APK_DIR}/quark-v${VERSION}-universal.apk"
            fi
        else
            apk_base="$(basename "${APK_PATH}")"
            if [[ "${apk_base}" =~ ^quark-v([0-9]+\.[0-9]+\.[0-9]+)-universal\.apk$ ]]; then
                VERSION="${BASH_REMATCH[1]}"
            fi
        fi
    fi
    [[ -n "${APK_PATH}" && -f "${APK_PATH}" && -s "${APK_PATH}" ]] || play_die \
        "no Play-signed universal APK found in '${APK_DIR}'." \
        "Run 'make download/frontend/android/play-apk' first, or pass --apk PATH."
fi

if [[ -z "${VERSION}" ]]; then
    VERSION="$(git -C "${REPO_ROOT}" describe --tags --abbrev=0 2>/dev/null | sed -E 's/^v//' || true)"
fi

apk_base="$(basename "${APK_PATH}")"
if [[ "${apk_base}" =~ ^quark-v.+\.apk$ ]]; then
    APK_DEST_NAME="${apk_base}"
elif [[ -n "${VERSION}" ]]; then
    APK_DEST_NAME="quark-v${VERSION}-universal.apk"
else
    play_die "could not determine release version for '${APK_PATH}'." \
        "Pass --version X.Y.Z explicitly."
fi

ICON_SOURCE="${REPO_ROOT}/assets/quark.png"
[[ -f "${ICON_SOURCE}" && -s "${ICON_SOURCE}" ]] || play_die \
    "missing repository icon at '${ICON_SOURCE}'."

SPACES_KEY_ID="${SPACES_ACCESS_KEY_ID:-${AWS_ACCESS_KEY_ID:-}}"
SPACES_SECRET="${SPACES_SECRET_ACCESS_KEY:-${AWS_SECRET_ACCESS_KEY:-}}"
SPACES_BUCKET="${FDROID_SPACES_BUCKET:-autobutler-quark-releases}"
SPACES_PREFIX="${FDROID_SPACES_PREFIX:-fdroid/repo}"
SPACES_PREFIX="${SPACES_PREFIX#/}"
SPACES_PREFIX="${SPACES_PREFIX%/}"
SPACES_ENDPOINT="${FDROID_SPACES_ENDPOINT:-https://nyc3.digitaloceanspaces.com}"
SPACES_REGION="${FDROID_SPACES_REGION:-nyc3}"
AZURE_ACCOUNT="${AZURE_STORAGE_ACCOUNT:-quarkrelease}"
AZURE_CONTAINER_URL="${FDROID_AZURE_CONTAINER_URL:-https://${AZURE_ACCOUNT}.blob.core.windows.net/releases}"
AZURE_DEST_PATH="${FDROID_AZURE_DEST_PATH:-fdroid/repo}"

if [[ "${LOCAL_ONLY}" -eq 0 ]]; then
    if [[ -z "${SPACES_KEY_ID}" || -z "${SPACES_SECRET}" ]]; then
        play_die "SPACES_ACCESS_KEY_ID and SPACES_SECRET_ACCESS_KEY are required for publishing." \
            "Pass --local-only (or --dry-run) to build and verify locally without uploading."
    fi
    command -v aws >/dev/null 2>&1 || play_die \
        "'aws' CLI is required to upload the F-Droid repository to DigitalOcean Spaces."
    if [[ -n "${AZURE_STORAGE_SAS_TOKEN:-}" ]]; then
        command -v az >/dev/null 2>&1 || play_die \
            "'az' CLI is required when AZURE_STORAGE_SAS_TOKEN is set."
    fi
fi

WORK_DIR="$(mktemp -d)"
chmod 0700 "${WORK_DIR}"

scrub_config_secrets() {
    local cfg="${OUT_DIR}/config.yml"
    if [[ -f "${cfg}" ]]; then
        python3 - "${cfg}" <<'PY' 2>/dev/null || true
import os
import sys

cfg_path = sys.argv[1]
secret_keys = {"keystore", "keystorepass", "keypass"}
kept = []
with open(cfg_path, encoding="utf-8") as fh:
    for line in fh:
        key = line.split(":", 1)[0].strip()
        if key not in secret_keys:
            kept.append(line)
with open(cfg_path, "w", encoding="utf-8") as fh:
    fh.writelines(kept)
os.chmod(cfg_path, 0o600)
PY
    fi
}

cleanup() {
    scrub_config_secrets
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

if [[ -n "${EXPECTED_CERT_NORM}" ]]; then
    play_verify_apk_cert "${APK_PATH}" "${EXPECTED_CERT_NORM}" "$(play_format_sha256 "${EXPECTED_CERT_NORM}")" "${WORK_DIR}" "APK"
fi

command -v fdroid >/dev/null 2>&1 || play_die \
    "'fdroid' (fdroidserver) is required but not installed." \
    "On Ubuntu/Debian: sudo apt-get update && sudo apt-get install -y fdroidserver"

KEY_DNAME="CN=Quark F-Droid Repository, O=Autobutler LLC, C=US"
KEYSTORE_FILE=""
STORE_PASS=""
KEY_ALIAS=""
KEY_PASS=""

any_repo_secret=0
for var in FDROID_REPO_KEYSTORE_BASE64 FDROID_REPO_KEYSTORE_PASSWORD FDROID_REPO_KEY_ALIAS FDROID_REPO_KEY_PASSWORD; do
    if [[ -n "${!var:-}" ]]; then
        any_repo_secret=1
    fi
done

if [[ "${any_repo_secret}" -eq 0 ]]; then
    if [[ "${LOCAL_ONLY}" -eq 1 ]]; then
        echo "Local-only mode without FDROID_REPO_* secrets: generating ephemeral PKCS12 keystore." >&2
        KEYSTORE_FILE="${WORK_DIR}/ephemeral-fdroid-repo.p12"
        KEY_ALIAS="quark-fdroid-ephemeral"
        STORE_PASS="ephemeral-fdroid-$$"
        KEY_PASS="${STORE_PASS}"
        keytool -genkeypair -noprompt \
            -storetype PKCS12 \
            -keystore "${KEYSTORE_FILE}" \
            -storepass "${STORE_PASS}" \
            -keypass "${KEY_PASS}" \
            -alias "${KEY_ALIAS}" \
            -keyalg RSA -keysize 4096 -validity 365 \
            -dname "${KEY_DNAME}" >/dev/null 2>&1
        chmod 0600 "${KEYSTORE_FILE}"
    else
        play_die "FDROID_REPO_KEYSTORE_BASE64, FDROID_REPO_KEYSTORE_PASSWORD, FDROID_REPO_KEY_ALIAS, and FDROID_REPO_KEY_PASSWORD are required." \
            "See docs/android-release.md for generating the F-Droid repository keystore."
    fi
else
    missing_secret=0
    for var in FDROID_REPO_KEYSTORE_BASE64 FDROID_REPO_KEYSTORE_PASSWORD FDROID_REPO_KEY_ALIAS FDROID_REPO_KEY_PASSWORD; do
        if [[ -z "${!var:-}" ]]; then
            echo "Error: ${var} is not set." >&2
            missing_secret=1
        fi
    done
    if [[ "${missing_secret}" -ne 0 ]]; then
        play_die "all four FDROID_REPO_* signing variables must be set together." \
            "See docs/android-release.md."
    fi

    KEYSTORE_FILE="${WORK_DIR}/fdroid-repo.keystore"
    STORE_PASS="${FDROID_REPO_KEYSTORE_PASSWORD}"
    KEY_ALIAS="${FDROID_REPO_KEY_ALIAS}"
    KEY_PASS="${FDROID_REPO_KEY_PASSWORD}"

    if ! printf '%s' "${FDROID_REPO_KEYSTORE_BASE64}" | base64 --decode > "${KEYSTORE_FILE}" 2>/dev/null; then
        play_die "FDROID_REPO_KEYSTORE_BASE64 is not valid base64."
    fi
    [[ -s "${KEYSTORE_FILE}" ]] || play_die "FDROID_REPO_KEYSTORE_BASE64 decoded to an empty keystore."
    chmod 0600 "${KEYSTORE_FILE}"

    KS_ERR="${WORK_DIR}/keytool.err"
    if ! keytool -list -keystore "${KEYSTORE_FILE}" -storepass "${STORE_PASS}" >"${KS_ERR}" 2>&1; then
        play_die "FDROID_REPO_KEYSTORE_PASSWORD could not open the decoded F-Droid keystore." \
            "$(sed 's/^/    /' "${KS_ERR}")"
    fi
    if ! keytool -list -keystore "${KEYSTORE_FILE}" -storepass "${STORE_PASS}" -alias "${KEY_ALIAS}" >"${KS_ERR}" 2>&1; then
        play_die "FDROID_REPO_KEY_ALIAS '${KEY_ALIAS}' was not found in the F-Droid keystore." \
            "$(sed 's/^/    /' "${KS_ERR}")"
    fi
    if ! keytool -certreq -keystore "${KEYSTORE_FILE}" -storepass "${STORE_PASS}" -alias "${KEY_ALIAS}" -keypass "${KEY_PASS}" >"${KS_ERR}" 2>&1; then
        play_die "FDROID_REPO_KEY_PASSWORD could not unlock key '${KEY_ALIAS}'." \
            "$(sed 's/^/    /' "${KS_ERR}")"
    fi
    if grep -qi 'Different store and key passwords not supported' "${KS_ERR}" \
        && [[ "${KEY_PASS}" != "${STORE_PASS}" ]]; then
        play_die "PKCS12 keystores support only one password, so FDROID_REPO_KEY_PASSWORD must match FDROID_REPO_KEYSTORE_PASSWORD."
    fi
fi

REPO_CERT_RAW="$(keytool -list -v -keystore "${KEYSTORE_FILE}" \
    -storepass "${STORE_PASS}" \
    -alias "${KEY_ALIAS}" 2>/dev/null \
    | sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9A-Fa-f:]+).*/\1/p' | head -1)"
REPO_CERT_HEX="$(play_normalize_sha256 "${REPO_CERT_RAW}")"
if [[ ! "${REPO_CERT_HEX}" =~ ^[0-9A-F]{64}$ ]]; then
    play_die "could not read SHA-256 certificate fingerprint from F-Droid repository keystore."
fi
REPO_CERT_COLON="$(play_format_sha256 "${REPO_CERT_HEX}")"

PACKAGE_NAME="$(play_read_package_name "${REPO_ROOT}")"

mkdir -p "${OUT_DIR}"
rm -rf \
    "${OUT_DIR}/config.yml" \
    "${OUT_DIR}/metadata" \
    "${OUT_DIR}/repo" \
    "${OUT_DIR}/archive" \
    "${OUT_DIR}/tmp"

mkdir -p \
    "${OUT_DIR}/metadata/${PACKAGE_NAME}/en-US/images" \
    "${OUT_DIR}/repo/icons"

cp "${ICON_SOURCE}" "${OUT_DIR}/repo/icons/icon.png"
cp "${ICON_SOURCE}" "${OUT_DIR}/metadata/${PACKAGE_NAME}/en-US/images/icon.png"
cp "${APK_PATH}" "${OUT_DIR}/repo/${APK_DEST_NAME}"

cat > "${OUT_DIR}/metadata/${PACKAGE_NAME}.yml" <<'YAML'
Categories:
  - Internet
  - Connectivity
License: MIT-0
AuthorName: AutoButler
WebSite: https://github.com/autobutler-org/quark
SourceCode: https://github.com/autobutler-org/quark
IssueTracker: https://github.com/autobutler-org/quark/issues
Changelog: https://github.com/autobutler-org/quark/releases
Name: Quark
Summary: Self-hosted personal cloud for files, photos, docs, chat, and vault
Description: |-
  Quark is a self-hosted personal cloud that runs on hardware in your home.

  It includes files, photos, videos, music, books, calendar, end-to-end
  encrypted household chat and voice rooms, documents, sheets, slides,
  RSS/Atom feeds, and an end-to-end encrypted password vault with native
  Android autofill.

  Quark ships with zero Firebase or Google Play Services dependencies.
  APKs in this repository are signed by Google Play App Signing so installs
  share a single upgradeable signing lineage with Google Play and Obtainium.
YAML

python3 - \
    "${OUT_DIR}/config.yml" \
    "${REPO_URL}" \
    "${KEYSTORE_FILE}" \
    "${KEY_ALIAS}" \
    "${STORE_PASS}" \
    "${KEY_PASS}" \
    "${KEY_DNAME}" <<'PY'
import json
import os
import sys

cfg_path, repo_url, keystore, alias, store_pass, key_pass, dname = sys.argv[1:8]
description = (
    "Official self-hosted F-Droid repository for Quark, serving universal APKs "
    "signed by Google Play App Signing so installs share a single upgradeable "
    "signing lineage with Google Play and Obtainium."
)
lines = [
    f"repo_url: {json.dumps(repo_url)}\n",
    f"repo_name: {json.dumps('Quark F-Droid Repository')}\n",
    f"repo_icon: {json.dumps('icon.png')}\n",
    f"repo_description: {json.dumps(description)}\n",
    "archive_older: 0\n",
    f"keystore: {json.dumps(keystore)}\n",
    f"repo_keyalias: {json.dumps(alias)}\n",
    f"keystorepass: {json.dumps(store_pass)}\n",
    f"keypass: {json.dumps(key_pass)}\n",
    f"keydname: {json.dumps(dname)}\n",
]
fd = os.open(cfg_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as fh:
    fh.writelines(lines)
os.chmod(cfg_path, 0o600)
PY

echo "Building and signing F-Droid repository index in ${OUT_DIR}/repo..." >&2
(
    cd "${OUT_DIR}"
    fdroid update
)
scrub_config_secrets

REPO_DIR="${OUT_DIR}/repo"
[[ -f "${REPO_DIR}/index-v1.jar" && -s "${REPO_DIR}/index-v1.jar" ]] || play_die \
    "fdroid update did not produce '${REPO_DIR}/index-v1.jar'."
[[ -f "${REPO_DIR}/index-v2.json" && -s "${REPO_DIR}/index-v2.json" ]] || play_die \
    "fdroid update did not produce '${REPO_DIR}/index-v2.json'."
jq -e . "${REPO_DIR}/index-v2.json" >/dev/null 2>&1 || play_die \
    "'${REPO_DIR}/index-v2.json' is not valid JSON."

verify_signed_jar() {
    local jar_path="$1"
    local jar_out="${WORK_DIR}/jar-cert.txt"
    if ! keytool -printcert -jarfile "${jar_path}" >"${jar_out}" 2>&1; then
        play_die "keytool failed to inspect '${jar_path}'." \
            "$(sed 's/^/    /' "${jar_out}")"
    fi
    if grep -qi 'Not a signed jar file' "${jar_out}"; then
        play_die "'${jar_path}' is not signed."
    fi
    local jar_fp
    jar_fp="$(sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9A-Fa-f:]+).*/\1/p' "${jar_out}" | head -1)"
    jar_fp="$(play_normalize_sha256 "${jar_fp}")"
    if [[ "${jar_fp}" != "${REPO_CERT_HEX}" ]]; then
        play_die "signed index '${jar_path}' fingerprint (${jar_fp:-none}) does not match repository keystore (${REPO_CERT_HEX})."
    fi
}

verify_signed_jar "${REPO_DIR}/index-v1.jar"
if [[ -f "${REPO_DIR}/entry.jar" ]]; then
    verify_signed_jar "${REPO_DIR}/entry.jar"
fi

STAGED_APK="${REPO_DIR}/${APK_DEST_NAME}"
[[ -f "${STAGED_APK}" ]] || play_die \
    "staged APK '${STAGED_APK}' is missing after fdroid update."
if ! cmp -s "${APK_PATH}" "${STAGED_APK}"; then
    play_die "fdroid update modified '${STAGED_APK}'; Play's original APK signature must remain untouched."
fi
if [[ -n "${EXPECTED_CERT_NORM}" ]]; then
    play_verify_apk_cert "${STAGED_APK}" "${EXPECTED_CERT_NORM}" "$(play_format_sha256 "${EXPECTED_CERT_NORM}")" "${WORK_DIR}" "staged F-Droid APK"
fi

REPO_URL_NO_SCHEME="${REPO_URL#*://}"
FDROID_DEEP_LINK="fdroidrepos://${REPO_URL_NO_SCHEME}?fingerprint=${REPO_CERT_HEX}"
FDROID_HTTPS_LINK="${REPO_URL}?fingerprint=${REPO_CERT_HEX}"

echo "F-Droid repository ready." >&2
echo "  APK:          ${STAGED_APK}" >&2
echo "  Index v1:     ${REPO_DIR}/index-v1.jar" >&2
echo "  Index v2:     ${REPO_DIR}/index-v2.json" >&2
echo "  Repo URL:     ${REPO_URL}" >&2
echo "  Repo SHA-256: ${REPO_CERT_COLON}" >&2
echo "  Fingerprint:  ${REPO_CERT_HEX}" >&2
echo "  Add link:     ${FDROID_DEEP_LINK}" >&2
echo "  HTTPS link:   ${FDROID_HTTPS_LINK}" >&2

if [[ "${LOCAL_ONLY}" -eq 1 ]]; then
    echo "Local-only mode: skipping DigitalOcean Spaces and Azure Blob Storage upload." >&2
    exit 0
fi

# Partition repo/ into three hardlinked trees so APKs/icons always upload before
# index-v2.json, and index-v2.json always uploads before signed JAR entrypoints
# (index-v1.jar, entry.jar), preventing clients from ever seeing a dangling index.
STAGE_ASSETS="${WORK_DIR}/stage-assets"
STAGE_INDEX_DATA="${WORK_DIR}/stage-index-data"
STAGE_INDEX_JARS="${WORK_DIR}/stage-index-jars"

python3 - "${REPO_DIR}" "${STAGE_ASSETS}" "${STAGE_INDEX_DATA}" "${STAGE_INDEX_JARS}" <<'PY'
import os
import shutil
import sys

repo_dir, stage_assets, stage_data, stage_jars = sys.argv[1:5]
for d in (stage_assets, stage_data, stage_jars):
    os.makedirs(d, exist_ok=True)

def link_or_copy(src: str, dst: str) -> None:
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    try:
        os.link(src, dst)
    except OSError:
        shutil.copy2(src, dst)

for root, _, files in os.walk(repo_dir):
    rel_dir = os.path.relpath(root, repo_dir)
    for name in files:
        rel_path = name if rel_dir == "." else os.path.join(rel_dir, name)
        src_path = os.path.join(root, name)
        if rel_dir == "." and (name.startswith("index") or name.startswith("entry")):
            if name.endswith(".jar"):
                link_or_copy(src_path, os.path.join(stage_jars, rel_path))
            else:
                link_or_copy(src_path, os.path.join(stage_data, rel_path))
        else:
            link_or_copy(src_path, os.path.join(stage_assets, rel_path))
PY

SPACES_URI="s3://${SPACES_BUCKET}/${SPACES_PREFIX}"
echo "Uploading F-Droid assets (APKs and icons) to ${SPACES_URI}/..." >&2
AWS_ACCESS_KEY_ID="${SPACES_KEY_ID}" \
AWS_SECRET_ACCESS_KEY="${SPACES_SECRET}" \
AWS_DEFAULT_REGION="${SPACES_REGION}" \
AWS_REQUEST_CHECKSUM_CALCULATION=when_required \
AWS_RESPONSE_CHECKSUM_VALIDATION=when_required \
aws s3 sync "${STAGE_ASSETS}" "${SPACES_URI}/" \
    --endpoint-url "${SPACES_ENDPOINT}"

upload_spaces_dir() {
    local dir="$1"
    local file
    while IFS= read -r file; do
        [[ -n "${file}" ]] || continue
        AWS_ACCESS_KEY_ID="${SPACES_KEY_ID}" \
        AWS_SECRET_ACCESS_KEY="${SPACES_SECRET}" \
        AWS_DEFAULT_REGION="${SPACES_REGION}" \
        AWS_REQUEST_CHECKSUM_CALCULATION=when_required \
        AWS_RESPONSE_CHECKSUM_VALIDATION=when_required \
        aws s3 cp "${dir}/${file}" "${SPACES_URI}/${file}" \
            --endpoint-url "${SPACES_ENDPOINT}"
    done < <(cd "${dir}" && find . -maxdepth 1 -type f | sed 's#^\./##' | sort)
}

echo "Uploading F-Droid index files to ${SPACES_URI}/..." >&2
upload_spaces_dir "${STAGE_INDEX_DATA}"
upload_spaces_dir "${STAGE_INDEX_JARS}"

if [[ -n "${AZURE_STORAGE_SAS_TOKEN:-}" ]]; then
    echo "Mirroring F-Droid repository to Azure Blob Storage (${AZURE_CONTAINER_URL}/${AZURE_DEST_PATH})..." >&2
    for stage_dir in "${STAGE_ASSETS}" "${STAGE_INDEX_DATA}" "${STAGE_INDEX_JARS}"; do
        if [[ -n "$(find "${stage_dir}" -type f -print -quit 2>/dev/null)" ]]; then
            AZURE_STORAGE_ACCOUNT="${AZURE_ACCOUNT}" \
            az storage blob upload-batch \
                --source "${stage_dir}" \
                --destination "${AZURE_CONTAINER_URL}" \
                --destination-path "${AZURE_DEST_PATH}" \
                --tier Hot \
                --sas-token "${AZURE_STORAGE_SAS_TOKEN}" \
                --overwrite
        fi
    done
else
    echo "AZURE_STORAGE_SAS_TOKEN is not set; skipping Azure Blob Storage mirror." >&2
fi

echo "Published F-Droid repository to ${REPO_URL}" >&2

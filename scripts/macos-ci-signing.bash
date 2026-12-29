#! /usr/bin/env bash
# cspell:words codesign codesigning productbuild provisionprofile

# Prepares a macOS CI runner to sign the Mac app, for each of the two ways it ships:
#   - the Mac App Store: Apple Distribution and Mac Installer Distribution certificates
#     and a provisioning profile
#   - the notarized .dmg for testers: a Developer ID Application certificate
# A way none of whose secrets are set is skipped, so a release without them stays green.
# One with only some of them set is a mistake, and fails.
#
# Reads its inputs from the environment so nothing sensitive lands in argv or the log.

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/macos-ci-signing.bash

Prepares Mac App Store and Developer ID signing on a CI runner. macOS only.
Writes app_store=true|false and developer_id=true|false to $GITHUB_OUTPUT.

Mac App Store, skipped when none of these are set:
  MACOS_DIST_CERTS_P12_BASE64         base64 of a .p12 with the Apple Distribution and
                                      Mac Installer Distribution certificates
  MACOS_DIST_CERTS_PASSWORD           password protecting that .p12
  MACOS_PROVISIONING_PROFILE_BASE64   base64 of the Mac App Store .provisionprofile

  MACOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE_BASE64
                                      base64 of the notification extension's Mac App Store
                                      .provisionprofile. Optional: without it the app shows
                                      no chat alerts while it is closed.

Notarized .dmg, skipped when none of these are set:
  MACOS_DEVELOPER_ID_CERT_P12_BASE64  base64 of the Developer ID Application .p12
  MACOS_DEVELOPER_ID_CERT_PASSWORD    password protecting that .p12

Both also need the App Store Connect API key the iOS release uses:
  APP_STORE_CONNECT_KEY_ID, APP_STORE_CONNECT_ISSUER_ID, APP_STORE_CONNECT_PRIVATE_KEY

See docs/macos-release.md for how to obtain each one.
USAGE
}

case "${1:-}" in
    "") ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Error: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
esac

# configured WHAT SECRET... is false when none of the secrets are set, and exits when only
# some are, or when the API key both ways need is missing.
configured() {
    local what="$1" name set=0
    shift
    local missing=()
    for name in "$@"; do
        if [[ -n "${!name:-}" ]]; then set=1; else missing+=("${name}"); fi
    done
    if [[ "${set}" -eq 0 ]]; then
        echo "No signing secrets are set, so skipping ${what}. See docs/macos-release.md to add them."
        return 1
    fi
    for name in APP_STORE_CONNECT_KEY_ID APP_STORE_CONNECT_ISSUER_ID APP_STORE_CONNECT_PRIVATE_KEY; do
        [[ -n "${!name:-}" ]] || missing+=("${name}")
    done
    if [[ "${#missing[@]}" -gt 0 ]]; then
        for name in "${missing[@]}"; do echo "Error: ${name} is not set, and ${what} needs it." >&2; done
        echo "  Fix: add it as a GitHub Actions secret (docs/macos-release.md), or remove the others to skip it." >&2
        exit 1
    fi
}

app_store=false
developer_id=false
if configured "the Mac App Store package" \
    MACOS_DIST_CERTS_P12_BASE64 MACOS_DIST_CERTS_PASSWORD MACOS_PROVISIONING_PROFILE_BASE64; then
    app_store=true
fi
if configured "the notarized .dmg" \
    MACOS_DEVELOPER_ID_CERT_P12_BASE64 MACOS_DEVELOPER_ID_CERT_PASSWORD; then
    developer_id=true
fi

finish() {
    printf 'app_store=%s\ndeveloper_id=%s\n' "${app_store}" "${developer_id}" >>"${GITHUB_OUTPUT:-/dev/stdout}"
    exit 0
}
[[ "${app_store}" == true || "${developer_id}" == true ]] || finish

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: macOS code signing requires macOS (found $(uname -s))." >&2
    echo "  Fix: run this job on a macOS runner." >&2
    exit 1
fi

umask 077
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

# decode SECRET FILE
decode() {
    if ! printf '%s' "${!1}" | base64 --decode >"$2" 2>/dev/null || [[ ! -s "$2" ]]; then
        echo "Error: $1 is not the base64 of a file." >&2
        echo "  Fix: base64 -i <file> | gh secret set $1 --repo <owner>/<repo>" >&2
        exit 1
    fi
}

# Not in WORK_DIR, which the trap removes: later steps sign with this keychain. The
# workflow deletes it when the job ends.
KEYCHAIN="${HOME}/Library/Keychains/quark-signing.keychain-db"
KEYCHAIN_PASSWORD="$(uuidgen)"
mkdir -p "$(dirname "${KEYCHAIN}")"
security delete-keychain "${KEYCHAIN}" 2>/dev/null || true
security create-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"
security set-keychain-settings -lut 21600 "${KEYCHAIN}"
security unlock-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"

# import CERT_SECRET PASSWORD_SECRET
import() {
    decode "$1" "${WORK_DIR}/certs.p12"
    security import "${WORK_DIR}/certs.p12" -k "${KEYCHAIN}" -P "${!2}" -f pkcs12 \
        -T /usr/bin/codesign -T /usr/bin/productbuild -T /usr/bin/security >/dev/null
}
if [[ "${app_store}" == true ]]; then
    import MACOS_DIST_CERTS_P12_BASE64 MACOS_DIST_CERTS_PASSWORD
    PROFILE="${MACOS_PROVISIONING_PROFILE:-${HOME}/.config/quark/macos-app-store.provisionprofile}"
    mkdir -p "$(dirname "${PROFILE}")"
    decode MACOS_PROVISIONING_PROFILE_BASE64 "${PROFILE}"
    if [[ -n "${MACOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE_BASE64:-}" ]]; then
        decode MACOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE_BASE64 \
            "${HOME}/.config/quark/macos-notification-service-app-store.provisionprofile"
    fi
fi
if [[ "${developer_id}" == true ]]; then
    import MACOS_DEVELOPER_ID_CERT_P12_BASE64 MACOS_DEVELOPER_ID_CERT_PASSWORD
fi

# Without this, codesign blocks on a GUI prompt that no runner can answer.
security set-key-partition-list -S apple-tool:,apple:,codesign: \
    -s -k "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}" >/dev/null
# The list is quoted paths, one per line.
# shellcheck disable=SC2046
security list-keychains -d user -s "${KEYCHAIN}" $(security list-keychains -d user | tr -d '"')

KEY_DIR="${HOME}/.appstoreconnect/private_keys"
mkdir -p "${KEY_DIR}"
printf '%s' "${APP_STORE_CONNECT_PRIVATE_KEY}" >"${KEY_DIR}/AuthKey_${APP_STORE_CONNECT_KEY_ID}.p8"

# Names whatever is missing now, before the build spends its minutes.
PACKAGE="$(dirname "${BASH_SOURCE[0]}")/macos-package.bash"
if [[ "${app_store}" == true ]]; then "${PACKAGE}" check pkg; fi
if [[ "${developer_id}" == true ]]; then "${PACKAGE}" check dmg; fi
finish

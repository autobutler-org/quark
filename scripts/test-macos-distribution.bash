#! /usr/bin/env bash
# cspell:words codesign ditto hdiutil notarytool xattr xcrun

# Tests scripts/macos-ci-signing.bash and scripts/macos-package.bash with stubbed
# Apple tools, so they run on Linux too and never touch a keychain or the network.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SIGNING="${REPO_ROOT}/scripts/macos-ci-signing.bash"
PACKAGE="${REPO_ROOT}/scripts/macos-package.bash"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-macos-dist.XXXXXX")"
trap 'rm -rf "${WORK_DIR}"' EXIT

# Secrets in the caller's shell or .env must not reach a case that expects none.
unset MACOS_DIST_CERTS_P12_BASE64 MACOS_DIST_CERTS_PASSWORD MACOS_PROVISIONING_PROFILE_BASE64 \
    MACOS_DEVELOPER_ID_CERT_P12_BASE64 MACOS_DEVELOPER_ID_CERT_PASSWORD \
    APP_STORE_CONNECT_KEY_ID APP_STORE_CONNECT_ISSUER_ID APP_STORE_CONNECT_PRIVATE_KEY

export HOME="${WORK_DIR}/home" CALLS="${WORK_DIR}/calls" GITHUB_OUTPUT="${WORK_DIR}/output"
mkdir -p "${HOME}" "${WORK_DIR}/bin"

stub() {
    printf '#! /usr/bin/env bash\necho "%s $*" >>"${CALLS}"\n%s\n' "$1" "$2" >"${WORK_DIR}/bin/$1"
    chmod +x "${WORK_DIR}/bin/$1"
}
stub uname 'echo Darwin'
stub security 'echo "  1) AAAA \"Developer ID Application: Autobutler LLC (4NK7MWUA57)\""'
# Notes any file it signs that other users cannot read, which App Store Connect rejects.
stub codesign 'find "${@: -1}" ! -type l ! -perm -004 2>/dev/null | sed "s/^/unreadable /" >>"${CALLS}"'
stub ditto 'cp -R "$1" "$2"'
stub xattr ''
# The image is the last argument.
stub hdiutil 'if [[ "$1" == create ]]; then touch "${@: -1}"; fi'
stub xcrun 'if [[ "$*" == "notarytool submit"* ]]; then echo "{\"id\":\"1\",\"status\":\"${NOTARY_STATUS:-Accepted}\"}"; fi'
export PATH="${WORK_DIR}/bin:${PATH}"

failures=0
# expect EXIT TEXT LABEL COMMAND...
expect() {
    local want_exit="$1" want_text="$2" label="$3" out code=0
    shift 3
    : >"${CALLS}"
    : >"${GITHUB_OUTPUT}"
    out="$("$@" 2>&1)" || code=$?
    if [[ "${code}" -ne "${want_exit}" || "${out}" != *"${want_text}"* ]]; then
        echo "FAIL ${label}: wanted exit ${want_exit} and '${want_text}', got exit ${code}:" >&2
        sed 's/^/    /' <<<"${out}" >&2
        failures=1
    else
        echo "ok ${label}"
    fi
}
# assert LABEL COMMAND...
assert() {
    local label="$1"
    shift
    if "$@" >/dev/null 2>&1; then echo "ok ${label}"; else echo "FAIL ${label}" >&2; failures=1; fi
}
not() { ! "$@"; }

asc=(APP_STORE_CONNECT_KEY_ID=K APP_STORE_CONNECT_ISSUER_ID=I APP_STORE_CONNECT_PRIVATE_KEY=P)

expect 0 'skipping the Mac App Store' 'no secrets skips signing' "${SIGNING}"
assert 'no secrets turns the App Store package off' grep -qx 'app_store=false' "${GITHUB_OUTPUT}"
assert 'no secrets turns Developer ID signing off' grep -qx 'developer_id=false' "${GITHUB_OUTPUT}"
assert 'no secrets leaves the keychain alone' not grep -q '^security' "${CALLS}"

# What the repository holds for iOS alone.
expect 0 'skipping the notarized' 'the iOS API key alone skips signing' env "${asc[@]}" "${SIGNING}"
assert 'the iOS API key alone is not installed' not test -e "${HOME}/.appstoreconnect"

expect 1 'MACOS_PROVISIONING_PROFILE_BASE64 is not set' 'a half-configured App Store fails' \
    env "${asc[@]}" MACOS_DIST_CERTS_P12_BASE64=YQ== MACOS_DIST_CERTS_PASSWORD=p "${SIGNING}"
expect 1 'APP_STORE_CONNECT_KEY_ID is not set' 'Developer ID without the API key fails' \
    env MACOS_DEVELOPER_ID_CERT_P12_BASE64=YQ== MACOS_DEVELOPER_ID_CERT_PASSWORD=p "${SIGNING}"

app="${WORK_DIR}/quark.app"
mkdir -p "${app}/Contents/Frameworks/Outer.framework/Versions/A/Frameworks/inner.framework"
touch "${app}/Contents/Frameworks/plain.dylib"
mkdir -p "${app}/Contents/PlugIns/NotificationServiceExtension.appex"
touch "${app}/Contents/private.plist"
chmod 600 "${app}/Contents/private.plist"
dmg="${WORK_DIR}/quark.dmg"
key="${HOME}/.appstoreconnect/private_keys/AuthKey_K.p8"

expect 1 'no App Store Connect key' 'a signed image needs the API key' "${PACKAGE}" dmg "${app}" "${dmg}"
mkdir -p "$(dirname "${key}")"
touch "${key}"
# The stubbed tools cannot mount an image, so the final check is stubbed as well.
export MACOS_PACKAGE_CHECK=true

expect 1 'notarization ended as Invalid' 'a rejected image fails' \
    env "${asc[@]}" NOTARY_STATUS=Invalid "${PACKAGE}" dmg "${app}" "${dmg}"
assert 'a rejected image is not left behind' not test -e "${dmg}"

expect 0 "${dmg}" 'an accepted image is written' env "${asc[@]}" "${PACKAGE}" dmg "${app}" "${dmg}"
assert 'an accepted image exists' test -e "${dmg}"
assert 'an accepted image is stapled' grep -q 'stapler staple' "${CALLS}"
order="$(grep '^codesign.*--sign AAAA' "${CALLS}" | sed -E 's|.*/||' | tr '\n' ' ')"
assert "nested code is signed before what holds it (${order})" \
    grep -Eq 'inner\.framework .*Outer\.framework .*quark\.app quark\.dmg $' <<<"${order}"
assert 'every file in the app is readable by every user' not grep -q '^unreadable .*private.plist' "${CALLS}"
assert 'the image leaves out the notification extension' not grep -q 'appex' "${CALLS}"
assert 'plain libraries are signed too' grep -q 'plain.dylib' <<<"${order}"

expect 0 "${dmg}" 'an unsigned image needs no identity' env NOTARY_STATUS=Invalid "${PACKAGE}" dmg --unsigned "${app}" "${dmg}"
assert 'an unsigned image is not sent to Apple' not grep -q notarytool "${CALLS}"

expect 2 'Usage:' 'no arguments shows usage' "${PACKAGE}"

assert 'release.yml calls release-macos.yml' \
    grep -q 'uses: ./.github/workflows/release-macos.yml' "${REPO_ROOT}/.github/workflows/release.yml"

exit "${failures}"

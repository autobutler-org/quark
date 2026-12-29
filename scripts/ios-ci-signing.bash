#! /usr/bin/env bash

# Prepares a macOS CI runner to produce a signed App Store build:
#   1. imports the Apple Distribution certificate into a throwaway keychain
#   2. installs the App Store provisioning profiles of the app and its
#      notification extension
#   3. writes an ExportOptions plist wired for manual signing
#
# Reads its inputs from the environment so nothing sensitive lands in argv or
# in the shell history of a runner log.

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/ios-ci-signing.bash [--out PATH]

Prepares iOS App Store code signing on a CI runner. macOS only.

Options:
  --out PATH   Where to write the generated ExportOptions plist.
               Default: ios/ExportOptions.ci.plist
  -h, --help   Show this help.

Required environment variables:
  IOS_DIST_CERT_P12_BASE64        base64 of the Apple Distribution .p12
  IOS_DIST_CERT_PASSWORD          password protecting that .p12
  IOS_PROVISIONING_PROFILE_BASE64 base64 of the app's App Store .mobileprovision
  IOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE_BASE64
                                  base64 of the App Store .mobileprovision of
                                  org.autobutler.quark.NotificationServiceExtension

To produce the base64 values locally:
  base64 -i Certificates.p12 | pbcopy
  base64 -i Quark_App_Store.mobileprovision | pbcopy

See docs/ios-release.md for how to obtain the certificate and profile.
USAGE
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="ios/ExportOptions.ci.plist"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --out) OUT="${2:?--out needs a path}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'"; echo; usage; exit 2 ;;
    esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: iOS code signing requires macOS (found $(uname -s))."
    echo "  Fix: run this job on a macos-* runner."
    exit 1
fi

missing=0
for var in IOS_DIST_CERT_P12_BASE64 IOS_DIST_CERT_PASSWORD IOS_PROVISIONING_PROFILE_BASE64 \
    IOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE_BASE64; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: ${var} is not set."
        missing=1
    fi
done
if [[ "${missing}" -ne 0 ]]; then
    echo
    echo "These come from GitHub Actions secrets. Run with --help for how to generate them,"
    echo "or see docs/ios-release.md."
    exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

CERT_PATH="${WORK_DIR}/dist.p12"
decode_secret() {
    local var_name="$1" out="$2" what="$3"
    if ! printf '%s' "${!var_name}" | base64 --decode > "${out}" 2>/dev/null; then
        echo "Error: ${var_name} is not valid base64."
        echo "  Set it from the file's base64, not the file itself:"
        echo "    base64 -i <file> | gh secret set ${var_name} --repo <owner>/<repo>"
        exit 1
    fi
    if [[ ! -s "${out}" ]]; then
        echo "Error: ${var_name} decoded to an empty ${what}."
        exit 1
    fi
}
decode_secret IOS_DIST_CERT_P12_BASE64 "${CERT_PATH}" "certificate"

# A dedicated keychain keeps the runner's login keychain untouched and lets the
# job leave no credentials behind. The password is ephemeral and never leaves
# this process.
#
# It must NOT live in WORK_DIR: that is removed by the EXIT trap, which would delete
# the keychain the moment this script finishes and leave the search list pointing at a
# file that no longer exists. Later build steps would then fail with "no Apple
# Distribution identity" despite this script reporting success.
KEYCHAIN_DIR="${HOME}/Library/Keychains"
mkdir -p "${KEYCHAIN_DIR}"
KEYCHAIN="${KEYCHAIN_DIR}/quark-signing.keychain-db"
# Recreate from scratch so a rerun on a warm runner cannot inherit stale contents.
security delete-keychain "${KEYCHAIN}" 2>/dev/null || true
KEYCHAIN_PASSWORD="$(uuidgen)"

security create-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"
security set-keychain-settings -lut 21600 "${KEYCHAIN}"
security unlock-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"
security import "${CERT_PATH}" \
    -k "${KEYCHAIN}" \
    -P "${IOS_DIST_CERT_PASSWORD}" \
    -T /usr/bin/codesign \
    -T /usr/bin/security \
    -f pkcs12 \
    -A >/dev/null
# Without this, codesign blocks on a GUI prompt that no runner can answer.
security set-key-partition-list \
    -S apple-tool:,apple:,codesign: \
    -s -k "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}" >/dev/null
security list-keychains -d user -s "${KEYCHAIN}" $(security list-keychains -d user | tr -d '"')

if ! security find-identity -v -p codesigning "${KEYCHAIN}" | grep -q "Apple Distribution"; then
    echo "Error: no 'Apple Distribution' identity found after importing the .p12."
    echo "  The certificate is probably an Apple Development cert, or the export"
    echo "  omitted its private key. Re-export from Keychain Access selecting BOTH"
    echo "  the certificate and its private key."
    exit 1
fi

# Check again without naming the keychain. Everything downstream -- xcodebuild,
# codesign, check/frontend/ios/release -- resolves identities through the default
# search list, so verifying only the keychain we just built would miss a search-list
# problem and fail later with a far less obvious message.
if ! security find-identity -v -p codesigning | grep -q "Apple Distribution"; then
    echo "Error: the identity imported but is not visible through the default keychain"
    echo "  search list, so codesign and xcodebuild will not find it."
    echo "  Current search list:"
    security list-keychains -d user | sed 's/^/    /'
    exit 1
fi

# `flutter build ipa` archives using the project's own signing settings, and the targets
# specify none -- so Xcode falls back to automatic signing, which needs an Apple ID in
# Xcode > Settings > Accounts and fails on a runner with "No Accounts: Add a new account
# in Accounts settings."
#
# No target defines a CODE_SIGN_STYLE or CODE_SIGN_IDENTITY of its own, and each uses an
# xcconfig as the base configuration for its Release build, so settings appended there
# reach the archive. Later assignments win in an xcconfig, so this must go at the end,
# after the includes.
MARKER="// --- quark ci signing (generated; not for commit) ---"
PROFILES_PLIST=""

# install_profile SECRET BUNDLE_ID XCCONFIG
# Installs the profile in SECRET, which has to be BUNDLE_ID's, and signs the target built
# from XCCONFIG with it.
install_profile() {
    local secret="$1" bundle_id="$2" xcconfig="${REPO_ROOT}/$3"
    local path="${WORK_DIR}/${bundle_id}.mobileprovision"
    local plist="${WORK_DIR}/${bundle_id}.plist"
    decode_secret "${secret}" "${path}" "profile"

    # Read the profile's own metadata rather than hardcoding a name that Apple may
    # regenerate. The profile is a CMS-signed plist.
    #
    # Do not silence this: under `set -e` a suppressed failure here exits the script with
    # no output at all, which is the least debuggable thing it can do.
    if ! security cms -D -i "${path}" > "${plist}" 2>"${WORK_DIR}/cms.err"; then
        echo "Error: ${secret} did not decode to a valid"
        echo "  .mobileprovision file. 'security cms' said:"
        sed 's/^/    /' "${WORK_DIR}/cms.err"
        echo
        echo "  Decoded $(wc -c < "${path}" | tr -d ' ') bytes; first 16 bytes were:"
        echo "    $(head -c 16 "${path}" | xxd -p 2>/dev/null || true)"
        echo "  A real profile begins with an ASN.1 SEQUENCE (hex 3082...)."
        echo
        echo "  Regenerate the secret with:"
        echo "    base64 -i <file>.mobileprovision \\"
        echo "      | gh secret set ${secret} --repo <owner>/<repo>"
        exit 1
    fi

    local name uuid app_id
    name="$(/usr/libexec/PlistBuddy -c 'Print :Name' "${plist}")"
    uuid="$(/usr/libexec/PlistBuddy -c 'Print :UUID' "${plist}")"
    TEAM_ID="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "${plist}")"
    app_id="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "${plist}")"

    if [[ "${app_id}" != "${TEAM_ID}.${bundle_id}" ]]; then
        echo "Error: ${secret} holds '${name}', the profile of ${app_id#"${TEAM_ID}."}."
        echo "  It needs the App Store profile of ${bundle_id}."
        exit 1
    fi

    if /usr/libexec/PlistBuddy -c 'Print :ProvisionedDevices' "${plist}" >/dev/null 2>&1; then
        echo "Error: '${name}' is a development or ad-hoc profile (it lists devices)."
        echo "  App Store distribution needs a profile of type 'App Store Connect'."
        echo "  Create one at https://developer.apple.com/account/resources/profiles"
        exit 1
    fi

    # Xcode-managed profiles are the ones automatic signing generates for you. Manual
    # signing refuses them outright -- "is Xcode managed, but signing settings require a
    # manually managed profile" -- and the archive only discovers that ~40s in. Catch it now.
    if [[ "$(/usr/libexec/PlistBuddy -c 'Print :IsXcodeManaged' "${plist}" 2>/dev/null)" == "true" ]]; then
        echo "Error: '${name}' is an Xcode-managed profile."
        echo "  CI signs manually, and Xcode refuses to use a managed profile that way."
        echo "  Reusing the one Xcode created locally will not work, however convenient."
        echo
        echo "  Fix: create a manually managed profile at"
        echo "       https://developer.apple.com/account/resources/profiles"
        echo "       Type 'App Store Connect', App ID '${bundle_id}', your Apple Distribution"
        echo "       certificate. Then:"
        echo "         base64 -i <downloaded>.mobileprovision \\"
        echo "           | gh secret set ${secret} --repo <owner>/<repo>"
        exit 1
    fi

    # Xcode 16 moved the profile directory. xcodebuild still reads the legacy path, but
    # which one wins depends on the toolchain version on the runner, so install to both.
    local dir
    for dir in \
        "${HOME}/Library/MobileDevice/Provisioning Profiles" \
        "${HOME}/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
        mkdir -p "${dir}"
        cp "${path}" "${dir}/${uuid}.mobileprovision"
    done

    if [[ ! -f "${xcconfig}" ]]; then
        echo "Error: ${xcconfig} not found."
        exit 1
    fi
    # Idempotent: drop any block a previous run left behind. Truncating by line number
    # avoids sed delimiter trouble -- the marker contains '/' characters.
    if grep -qF "${MARKER}" "${xcconfig}"; then
        local marker_line
        marker_line="$(grep -nF "${MARKER}" "${xcconfig}" | head -1 | cut -d: -f1)"
        head -n "$((marker_line - 1))" "${xcconfig}" > "${xcconfig}.tmp"
        command mv -f "${xcconfig}.tmp" "${xcconfig}"
    fi
    cat >> "${xcconfig}" <<XCCONFIG
${MARKER}
CODE_SIGN_STYLE = Manual
CODE_SIGN_IDENTITY = Apple Distribution
PROVISIONING_PROFILE_SPECIFIER = ${name}
DEVELOPMENT_TEAM = ${TEAM_ID}
XCCONFIG

    PROFILES_PLIST+="
		<key>${bundle_id}</key>
		<string>${name}</string>"
    echo "  ${bundle_id}: ${name} (${uuid}), pinned in ${xcconfig#"${REPO_ROOT}/"}"
}

echo "Installing profiles."
install_profile IOS_PROVISIONING_PROFILE_BASE64 org.autobutler.quark \
    ios/Flutter/Release.xcconfig
install_profile IOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE_BASE64 \
    org.autobutler.quark.NotificationServiceExtension \
    ios/NotificationServiceExtension/NotificationServiceExtension.xcconfig

cat > "${OUT}" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<!-- Generated by scripts/ios-ci-signing.bash. Do not commit. -->
	<key>method</key>
	<string>app-store-connect</string>
	<key>teamID</key>
	<string>${TEAM_ID}</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>signingCertificate</key>
	<string>Apple Distribution</string>
	<key>provisioningProfiles</key>
	<dict>${PROFILES_PLIST}
	</dict>
	<key>destination</key>
	<string>export</string>
	<key>uploadSymbols</key>
	<true/>
	<key>stripSwiftSymbols</key>
	<true/>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
</dict>
</plist>
PLIST

plutil -lint "${OUT}" >/dev/null

echo "Signing ready."
echo "  Team:    ${TEAM_ID}"
echo "  Export:  ${OUT}"
echo "  Keychain: ${KEYCHAIN}"

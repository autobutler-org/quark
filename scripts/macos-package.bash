#! /usr/bin/env bash
# cspell:words codesign ditto hdiutil notarytool productbuild provisionprofile UDZO xattr xcrun

# Signs a built macOS app and packages it for the Mac App Store (.pkg) or for testers
# (a notarized .dmg). Both sign a copy, so one build serves both.
#
# Only the .pkg can be woken by a push (#5901), and only with the notification extension's
# profile: macOS refuses to run code that claims push or a keychain group without one. Any
# other package leaves the extension out, and the app sees it is not signed for push.

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/macos-package.bash pkg APP OUT
       scripts/macos-package.bash dmg [--unsigned] APP OUT
       scripts/macos-package.bash check pkg|dmg

  pkg         Sign APP for the Mac App Store and write an installer package to OUT.
  dmg         Sign APP with Developer ID, write a disk image to OUT, and have Apple
              notarize it. --unsigned needs no certificate and skips notarization:
              Gatekeeper blocks the result on any other Mac.
  check       Check that this Mac has what pkg or dmg needs, without building.

Environment:
  MACOS_PROVISIONING_PROFILE   the Mac App Store profile, for pkg. Default:
                               ~/.config/quark/macos-app-store.provisionprofile
  MACOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE
                               the notification extension's Mac App Store profile, for pkg.
                               Without one, Quark shows no chat alerts while it is closed.
                               Default: ~/.config/quark/macos-notification-service-app-store.provisionprofile
  APP_STORE_CONNECT_KEY_ID     the API key that notarizes, for dmg. Its .p8 is read from
  APP_STORE_CONNECT_ISSUER_ID  ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8

Normally run through 'make build/frontend/macos/pkg' and 'make build/frontend/macos/dmg'.
See docs/macos-release.md for how to obtain each one.
USAGE
}

die() {
    echo "Error: $1" >&2
    shift
    for line in "$@"; do echo "  ${line}" >&2; done
    exit 1
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEAM_ID="4NK7MWUA57"
APP_ID="${TEAM_ID}.org.autobutler.quark"
ENTITLEMENTS="${REPO_ROOT}/macos/Runner/Release.entitlements"
PROFILE="${MACOS_PROVISIONING_PROFILE:-${HOME}/.config/quark/macos-app-store.provisionprofile}"
EXTENSION_ID="${APP_ID}.NotificationServiceExtension"
EXTENSION_ENTITLEMENTS="${REPO_ROOT}/macos/NotificationServiceExtension/NotificationServiceExtension.entitlements"
EXTENSION_PROFILE="${MACOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE:-${HOME}/.config/quark/macos-notification-service-app-store.provisionprofile}"
KEYCHAIN_GROUP="${APP_ID}.push"
# The tests stub the Apple tools, which leaves nothing real to check.
CHECK="${MACOS_PACKAGE_CHECK:-${REPO_ROOT}/scripts/check-macos-package.bash}"

checking=false
if [[ "${1:-}" == check ]]; then checking=true; shift; fi
kind="${1:-}"
case "${kind}" in
    pkg|dmg) shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
unsigned=false
if [[ "${kind}" == dmg && "${1:-}" == --unsigned ]]; then unsigned=true; shift; fi
if [[ "${checking}" == true ]]; then want=0; else want=2; fi
if [[ $# -ne "${want}" ]]; then usage >&2; exit 2; fi

[[ "$(uname -s)" == "Darwin" ]] || die "packaging the macOS app requires macOS (found $(uname -s))."

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

# identity KIND prints `HASH NAME` for this team's first valid certificate of that kind.
identity() {
    local found
    # No -p codesigning: an installer certificate is not a code signing one.
    found="$(security find-identity -v \
        | sed -nE "s/^ *[0-9]+\) ([0-9A-F]+) \"($1: .*\(${TEAM_ID}\))\".*/\1 \2/p" | sed -n 1p)"
    [[ -n "${found}" ]] || die "no valid '$1' certificate for team ${TEAM_ID} in your keychain." \
        "Fix: create it in Xcode > Settings > Accounts > Manage Certificates, or import" \
        "     its .p12 with the private key. See docs/macos-release.md."
    echo "${found}"
}

profile_value() { /usr/libexec/PlistBuddy -c "Print :$1" "${WORK_DIR}/profile.plist" 2>/dev/null; }

# check_profile FILE ID exits unless FILE is a Mac App Store profile for the App ID ID, and
# leaves it open for profile_value.
check_profile() {
    local file="$1" id="$2"
    [[ -f "${file}" ]] || die "no Mac App Store provisioning profile at ${file}." \
        "Fix: create one at https://developer.apple.com/account/resources/profiles and save it" \
        "     there. See docs/macos-release.md."
    security cms -D -i "${file}" >"${WORK_DIR}/profile.plist" 2>/dev/null \
        || die "${file} is not a provisioning profile."
    if [[ "$(profile_value Platform:0)" != OSX ]] || profile_value ProvisionedDevices >/dev/null \
        || [[ "$(profile_value ProvisionsAllDevices)" == true ]] \
        || [[ "$(profile_value Entitlements:com.apple.application-identifier)" != "${id}" ]]; then
        die "${file} is not a Mac App Store profile for ${id}." \
            "Fix: create one of type 'Mac App Store Connect' at" \
            "     https://developer.apple.com/account/resources/profiles"
    fi
}

push=false
if [[ "${kind}" == pkg ]]; then
    app_identity="$(identity 'Apple Distribution')"
    installer_identity="$(identity '3rd Party Mac Developer Installer')"
    if [[ -n "${MACOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE:-}" || -f "${EXTENSION_PROFILE}" ]]; then
        push=true
        check_profile "${EXTENSION_PROFILE}" "${EXTENSION_ID}"
    else
        echo "No profile for ${EXTENSION_ID}, so this build shows no chat alerts while Quark is closed." \
            "See docs/macos-release.md."
    fi
    check_profile "${PROFILE}" "${APP_ID}"
    if [[ "${push}" == true && "$(profile_value Entitlements:com.apple.developer.aps-environment)" != production ]]; then
        die "${PROFILE} does not allow push notifications." \
            "Fix: turn on Push Notifications for org.autobutler.quark at" \
            "     https://developer.apple.com/account/resources/identifiers, then create the profile again."
    fi
elif [[ "${unsigned}" == false ]]; then
    app_identity="$(identity 'Developer ID Application')"
    api_key="${HOME}/.appstoreconnect/private_keys/AuthKey_${APP_STORE_CONNECT_KEY_ID:-}.p8"
    if [[ -z "${APP_STORE_CONNECT_KEY_ID:-}" || -z "${APP_STORE_CONNECT_ISSUER_ID:-}" || ! -f "${api_key}" ]]; then
        die "no App Store Connect key to notarize with." \
            "Fix: set APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID, and save the key at" \
            "     ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8, as for iOS (docs/ios-release.md)."
    fi
fi
if [[ "${checking}" == true ]]; then
    echo "macOS ${kind} release prerequisites OK."
    exit 0
fi

app="$1"
out="$2"
[[ -d "${app}" ]] || die "${app} does not exist." "Fix: make build/frontend/macos"

mkdir "${WORK_DIR}/image"
signed="${WORK_DIR}/image/quark.app"
ditto "${app}" "${signed}"
cp "${ENTITLEMENTS}" "${WORK_DIR}/app.entitlements"
extension="${signed}/Contents/PlugIns/NotificationServiceExtension.appex"
if [[ "${push}" == false ]]; then rm -rf "${extension}"; fi

if [[ "${kind}" == pkg ]]; then
    sign=(codesign --force --timestamp --sign "${app_identity%% *}")
    cp "${PROFILE}" "${signed}/Contents/embedded.provisionprofile"
    # TestFlight refuses a build whose signature does not claim the profile's identifiers.
    /usr/libexec/PlistBuddy \
        -c "Add :com.apple.application-identifier string ${APP_ID}" \
        -c "Add :com.apple.developer.team-identifier string ${TEAM_ID}" \
        "${WORK_DIR}/app.entitlements"
    if [[ "${push}" == true ]]; then
        [[ -d "${extension}" ]] || die "${app} holds no NotificationServiceExtension.appex." \
            "Fix: build it again with 'make build/frontend/macos'."
        cp "${EXTENSION_PROFILE}" "${extension}/Contents/embedded.provisionprofile"
        # The app's own group comes first, because what it saves without naming a group (the
        # session among it) goes to the first one, and the extension must not see that.
        /usr/libexec/PlistBuddy \
            -c "Add :com.apple.developer.aps-environment string production" \
            -c "Add :keychain-access-groups array" \
            -c "Add :keychain-access-groups:0 string ${APP_ID}" \
            -c "Add :keychain-access-groups:1 string ${KEYCHAIN_GROUP}" \
            "${WORK_DIR}/app.entitlements"
        cp "${EXTENSION_ENTITLEMENTS}" "${WORK_DIR}/extension.entitlements"
        /usr/libexec/PlistBuddy \
            -c "Add :com.apple.application-identifier string ${EXTENSION_ID}" \
            -c "Add :com.apple.developer.team-identifier string ${TEAM_ID}" \
            -c "Add :keychain-access-groups array" \
            -c "Add :keychain-access-groups:0 string ${KEYCHAIN_GROUP}" \
            "${WORK_DIR}/extension.entitlements"
    fi
elif [[ "${unsigned}" == true ]]; then
    # No hardened runtime: its library validation refuses frameworks that carry no team.
    sign=(codesign --force --sign -)
else
    sign=(codesign --force --timestamp --options runtime --sign "${app_identity%% *}")
fi

# App Store Connect rejects files that only their owner can read. The profile is one,
# because macos-ci-signing.bash installs it under umask 077.
chmod -R a+rX "${signed}"
# App Store Connect rejects a package holding files with the quarantine attribute, which a
# profile downloaded in a browser carries.
xattr -cr "${signed}"
# Deepest first, because signing a bundle seals the code inside it.
while IFS= read -r -d '' code; do
    if [[ "${code}" == "${extension}" ]]; then
        "${sign[@]}" --entitlements "${WORK_DIR}/extension.entitlements" "${code}"
    else
        "${sign[@]}" "${code}"
    fi
done < <(find "${signed}/Contents" -depth \
    \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' -o -name '*.xpc' -o -name '*.app' \) \
    ! -type l -print0)
"${sign[@]}" --entitlements "${WORK_DIR}/app.entitlements" "${signed}"

package="${WORK_DIR}/$(basename "${out}")"
check=("${CHECK}")
if [[ "${kind}" == pkg ]]; then
    productbuild --component "${signed}" /Applications --sign "${installer_identity#* }" "${package}"
else
    ln -s /Applications "${WORK_DIR}/image/Applications"
    hdiutil create -quiet -volname Quark -srcfolder "${WORK_DIR}/image" -format UDZO "${package}"
    if [[ "${unsigned}" == true ]]; then
        check+=(--unsigned)
    else
        codesign --force --timestamp --sign "${app_identity%% *}" "${package}"
        notary=(--key "${api_key}" --key-id "${APP_STORE_CONNECT_KEY_ID}" --issuer "${APP_STORE_CONNECT_ISSUER_ID}")
        echo "Waiting for Apple to notarize $(basename "${out}")..."
        # A rejection still exits 0, so read the status it reports.
        result="$(xcrun notarytool submit "${package}" "${notary[@]}" --wait --timeout 30m --output-format json)"
        status="$(jq -r .status <<<"${result}")"
        if [[ "${status}" != Accepted ]]; then
            xcrun notarytool log "$(jq -r .id <<<"${result}")" "${notary[@]}" >&2 || true
            die "notarization ended as ${status}. Apple's log is above."
        fi
        xcrun stapler staple "${package}"
    fi
fi

"${check[@]}" "${package}"
mkdir -p "$(dirname "${out}")"
mv -f "${package}" "${out}"
echo "Built ${out}"

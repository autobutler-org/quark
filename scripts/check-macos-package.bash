#! /usr/bin/env bash
# cspell:words codesign hdiutil mountpoint nobrowse pkgutil provisionprofile tsnetbridge xcrun

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/check-macos-package.bash [--unsigned] FILE.pkg|FILE.dmg

Checks a packaged macOS app: a release build, holding the real tsnetbridge library
(scripts/check-macos-app.bash), with an intact signature. A .pkg must also be signed for
the App Store and a .dmg notarized, unless --unsigned. An app signed for push must hold
the notification extension, signed for the keychain group the two share, and an app that is
not must not hold it.

Exits 0 when clean, 1 naming the problem otherwise.
USAGE
}

die() {
    echo "macOS package check: $1" >&2
    exit 1
}

unsigned=false
if [[ "${1:-}" == --unsigned ]]; then unsigned=true; shift; fi
if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then usage; exit 0; fi
if [[ $# -ne 1 ]]; then usage >&2; exit 2; fi
file="$1"
[[ -f "${file}" ]] || die "${file} does not exist. Run 'make build/frontend/macos/pkg' or 'make build/frontend/macos/dmg' first."

WORK_DIR="$(mktemp -d)"
contents="${WORK_DIR}/contents"
cleanup() {
    hdiutil detach -quiet -force "${contents}" 2>/dev/null || true
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

case "${file}" in
    *.pkg)
        if [[ "${unsigned}" == false ]]; then
            pkgutil --check-signature "${file}" >/dev/null || die "${file} is not signed."
        fi
        pkgutil --expand-full "${file}" "${contents}"
        ;;
    *.dmg)
        if [[ "${unsigned}" == false ]]; then
            xcrun stapler validate -q "${file}" || die "${file} is not notarized."
        fi
        mkdir "${contents}"
        hdiutil attach -quiet -readonly -nobrowse -mountpoint "${contents}" "${file}"
        ;;
    *) die "${file} is neither a .pkg nor a .dmg." ;;
esac

app="$(find "${contents}" -maxdepth 5 -name quark.app -type d -print -quit)"
[[ -n "${app}" ]] || die "${file} holds no quark.app."
if [[ "${file}" == *.pkg && "${unsigned}" == false && ! -f "${app}/Contents/embedded.provisionprofile" ]]; then
    die "the app in ${file} has no provisioning profile."
fi
"$(dirname "${BASH_SOURCE[0]}")/check-macos-app.bash" "${app}"
# A debug Flutter build runs from a kernel blob, and starts only from Flutter's own tools.
if [[ -n "$(find "${app}" -name kernel_blob.bin -print -quit)" ]]; then
    die "${file} holds a debug build. Unset FLUTTER_BUILD_MODE and build it again."
fi
entitlements() { codesign -d --entitlements - --xml "$1" 2>/dev/null || true; }
extension="${app}/Contents/PlugIns/NotificationServiceExtension.appex"
if [[ "$(entitlements "${app}")" == *com.apple.developer.aps-environment* ]]; then
    [[ -d "${extension}" ]] || die "the app in ${file} is signed for push but holds no notification extension."
    [[ -f "${extension}/Contents/embedded.provisionprofile" ]] \
        || die "the notification extension in ${file} has no provisioning profile."
    for code in "${app}" "${extension}"; do
        [[ "$(entitlements "${code}")" == *org.autobutler.quark.push* ]] \
            || die "$(basename "${code}") in ${file} is not signed for the keychain group the app and its extension share."
    done
elif [[ -d "${extension}" ]]; then
    die "${file} holds the notification extension, but its app is not signed for push."
fi
codesign --verify --deep --strict "${app}" || die "the app's signature in ${file} is broken."
echo "macOS package check: ${file} is OK"

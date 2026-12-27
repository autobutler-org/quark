#! /usr/bin/env bash
# cspell:words dlib dmdf iscc makeappx signtool Squark winget

# Packages a built Windows app for the Microsoft Store (.msix) or as an installer (.exe).
# Both package a copy, so one build serves both.

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/windows-package.bash msix APP_DIR VERSION OUT
       scripts/windows-package.bash installer [--unsigned] APP_DIR VERSION OUT
       scripts/windows-package.bash check msix
       scripts/windows-package.bash check installer [--unsigned]

  msix        Write the Microsoft Store package of APP_DIR to OUT. It is not signed: the
              Store signs it.
  installer   Sign quark.exe and the libraries nobody signed, then write a signed installer
              to OUT. --unsigned needs no certificate: Windows warns about the result.
  check       Check that this PC has what msix or installer needs, without building.

VERSION is X.Y.Z.

Environment, for msix. Without them the package is for a test, not for the Store:
  WINDOWS_STORE_IDENTITY_NAME   Package/Identity/Name in Partner Center > Product identity
  WINDOWS_STORE_PUBLISHER       Package/Identity/Publisher there, CN=...

Environment, for a signed installer (Azure Artifact Signing):
  WINDOWS_SIGNING_ENDPOINT      e.g. https://eus.codesigning.azure.net/
  WINDOWS_SIGNING_ACCOUNT       the signing account
  WINDOWS_SIGNING_PROFILE       the certificate profile in it
  WINDOWS_SIGNING_DLIB          Azure.CodeSigning.Dlib.dll of Microsoft.ArtifactSigning.Client
  AZURE_TENANT_ID, AZURE_CLIENT_ID, AZURE_CLIENT_SECRET, or an 'az login'

Normally run through 'make build/frontend/windows/msix' and 'make build/frontend/windows/installer'.
See docs/windows-release.md for how to obtain each one.
USAGE
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGING="${REPO_ROOT}/windows/packaging"
# shellcheck source=scripts/windows-tools.bash
source "${REPO_ROOT}/scripts/windows-tools.bash"

checking=false
if [[ "${1:-}" == check ]]; then checking=true; shift; fi
kind="${1:-}"
case "${kind}" in
    msix|installer) shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
unsigned=false
if [[ "${kind}" == installer && "${1:-}" == --unsigned ]]; then unsigned=true; shift; fi
if [[ "${checking}" == true ]]; then want=0; else want=3; fi
if [[ $# -ne "${want}" ]]; then usage >&2; exit 2; fi

[[ "${OS:-}" == Windows_NT ]] || die "packaging the Windows app requires Windows." "Fix: run this in Git Bash on a Windows PC."

if [[ "${kind}" == msix ]]; then
    makeappx="$(sdk_tool makeappx)"
    identity_name="${WINDOWS_STORE_IDENTITY_NAME:-Autobutler.Quark}"
    publisher="${WINDOWS_STORE_PUBLISHER:-CN=Autobutler LLC}"
    # Both go into XML through sed.
    [[ "${identity_name}" =~ ^[A-Za-z0-9.-]{3,50}$ ]] \
        || die "WINDOWS_STORE_IDENTITY_NAME '${identity_name}' is not a package identity name." "See docs/windows-release.md."
    [[ "${publisher}" =~ ^CN=[A-Za-z0-9\ .,=-]+$ ]] \
        || die "WINDOWS_STORE_PUBLISHER '${publisher}' is not a publisher, which looks like CN=<id>." "See docs/windows-release.md."
else
    iscc="$(command -v iscc || true)"
    # The machine-wide install and winget's per-user one.
    for candidate in "/c/Program Files (x86)/Inno Setup 6/ISCC.exe" "${LOCALAPPDATA:-}/Programs/Inno Setup 6/ISCC.exe"; do
        [[ -n "${iscc}" || ! -f "${candidate}" ]] || iscc="${candidate}"
    done
    [[ -n "${iscc}" ]] || die "Inno Setup 6 is not installed." "Fix: winget install JRSoftware.InnoSetup"
    if [[ "${unsigned}" == false ]]; then
        signtool="$(sdk_tool signtool)"
        for name in WINDOWS_SIGNING_ENDPOINT WINDOWS_SIGNING_ACCOUNT WINDOWS_SIGNING_PROFILE WINDOWS_SIGNING_DLIB; do
            [[ -n "${!name:-}" ]] || die "${name} is not set, and signing the installer needs it." \
                "Fix: set it (docs/windows-release.md), or build one for yourself with WINDOWS_UNSIGNED=1."
        done
        [[ -f "${WINDOWS_SIGNING_DLIB}" ]] || die "WINDOWS_SIGNING_DLIB is '${WINDOWS_SIGNING_DLIB}', which does not exist."
    fi
fi
if [[ "${checking}" == true ]]; then
    echo "Windows ${kind} prerequisites OK."
    exit 0
fi

app="$1"
version="$2"
out="$3"
[[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the version '${version}' is not X.Y.Z." "Fix: pass BUILD_NAME=X.Y.Z"
[[ -d "${app}" ]] || die "${app} does not exist." "Fix: make build/frontend/windows"
"${REPO_ROOT}/scripts/check-windows-app.bash" "${app}"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR:?}"' EXIT
bundle="${WORK_DIR}/bundle"
cp -R "${app}" "${bundle}"
# Linker leftovers that nothing loads.
rm -f "${bundle:?}"/*.exp "${bundle:?}"/*.lib "${bundle:?}"/*.pdb
package="${WORK_DIR}/$(basename "${out}")"

if [[ "${kind}" == msix ]]; then
    cp -R "${PACKAGING}/assets" "${bundle}/assets"
    # The Store keeps the fourth number for itself.
    sed -e "s|@IDENTITY_NAME@|${identity_name}|" -e "s|@PUBLISHER@|${publisher}|" -e "s|@VERSION@|${version}.0|" \
        "${PACKAGING}/AppxManifest.xml" >"${bundle}/AppxManifest.xml"
    native "${makeappx}" pack /o /d "$(windows_path "${bundle}")" /p "$(windows_path "${package}")"
else
    define=("/DAppVersion=${version}" "/DBundleDir=$(windows_path "${bundle}")"
        "/DOutputDir=$(windows_path "${WORK_DIR}")" "/DOutputName=$(basename "${out}" .exe)")
    if [[ "${unsigned}" == false ]]; then
        jq -n --arg endpoint "${WINDOWS_SIGNING_ENDPOINT}" --arg account "${WINDOWS_SIGNING_ACCOUNT}" \
            --arg profile "${WINDOWS_SIGNING_PROFILE}" \
            '{Endpoint: $endpoint, CodeSigningAccountName: $account, CertificateProfileName: $profile}' \
            >"${WORK_DIR}/signing.json"
        sign=("$(windows_path "${signtool}")" sign /fd SHA256 /td SHA256 /tr http://timestamp.acs.microsoft.com
            /dlib "$(windows_path "${WINDOWS_SIGNING_DLIB}")" /dmdf "$(windows_path "${WORK_DIR}/signing.json")")
        while IFS= read -r -d '' file; do
            # Microsoft's own libraries arrive signed.
            native "${signtool}" verify /pa /q "$(windows_path "${file}")" >/dev/null 2>&1 \
                || native "${signtool}" "${sign[@]:1}" "$(windows_path "${file}")"
        done < <(find "${bundle}" \( -name '*.exe' -o -name '*.dll' \) -print0)
        # Inno Setup signs the installer and the uninstaller inside it. It writes a quote as
        # $q and the file as $f.
        command=""
        for word in "${sign[@]}"; do command+="\$q${word}\$q "; done
        define+=("/DSign" "/Squark=${command}\$f")
    fi
    native "${iscc}" /Qp "${define[@]}" "$(windows_path "${PACKAGING}/quark.iss")"
fi

[[ -f "${package}" ]] || die "no $(basename "${out}") was written."
mkdir -p "$(dirname "${out}")"
mv -f "${package}" "${out}"
echo "Built ${out}"

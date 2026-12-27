#! /usr/bin/env bash
# cspell:words makeappx signtool tsnetbridge unins

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/check-windows-package.bash [--unsigned] FILE.msix|FILE.exe

Opens a packaged Windows app and checks that it holds a release build with the real
tsnetbridge.dll (scripts/check-windows-app.bash). An installer must also be signed, unless
--unsigned, and is opened by installing it into a temporary directory and uninstalling it,
which it refuses to do on a PC where Quark is already installed.

Exits 0 when clean, 1 naming the problem otherwise.
USAGE
}

# shellcheck source=scripts/windows-tools.bash
source "$(dirname "${BASH_SOURCE[0]}")/windows-tools.bash"

unsigned=false
if [[ "${1:-}" == --unsigned ]]; then unsigned=true; shift; fi
if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then usage; exit 0; fi
if [[ $# -ne 1 ]]; then usage >&2; exit 2; fi
file="$1"
[[ -f "${file}" ]] || die "${file} does not exist." \
    "Fix: make build/frontend/windows/msix, or make build/frontend/windows/installer"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR:?}"' EXIT
contents="${WORK_DIR}/contents"
check_app="$(dirname "${BASH_SOURCE[0]}")/check-windows-app.bash"

case "${file}" in
    *.msix)
        makeappx="$(sdk_tool makeappx)"
        native "${makeappx}" unpack /p "$(windows_path "${file}")" /d "$(windows_path "${contents}")" >/dev/null \
            || die "${file} is not a valid package."
        "${check_app}" "${contents}"
        ;;
    *.exe)
        if [[ "${unsigned}" == false ]]; then
            signtool="$(sdk_tool signtool)"
            native "${signtool}" verify /pa /q "$(windows_path "${file}")" || die "${file} is not signed."
        fi
        # AppId in windows/packaging/quark.iss.
        key='HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\{6E0B7F3C-52C5-4C0B-9C53-6E3C0A6D8B51}_is1'
        if native reg query "${key}" >/dev/null 2>&1; then
            die "Quark is installed on this PC, and this check would replace it." "Fix: uninstall it first."
        fi
        silent=(/VERYSILENT /SUPPRESSMSGBOXES /NORESTART) # cspell:disable-line
        native "${file}" "${silent[@]}" "/DIR=$(windows_path "${contents}")" || die "${file} did not install."
        result=0
        "${check_app}" "${contents}" || result=1
        native "${contents}/unins000.exe" "${silent[@]}" || die "${file} did not uninstall."
        [[ "${result}" -eq 0 ]] || exit 1
        ;;
    *) die "${file} is neither a .msix nor an .exe." ;;
esac
echo "Windows package check: ${file} is OK"

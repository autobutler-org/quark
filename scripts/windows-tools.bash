#! /usr/bin/env bash
# cspell:words cygpath makeappx signtool winget

# Sourced by the scripts that package the Windows app, which run in Git Bash.

die() {
    echo "Error: $1" >&2
    shift
    for line in "$@"; do echo "  ${line}" >&2; done
    exit 1
}

# sdk_tool NAME prints the path of a Windows SDK tool, the newest one when it is not on PATH.
sdk_tool() {
    local found
    found="$(command -v "$1" || printf '%s\n' "/c/Program Files (x86)/Windows Kits/10/bin/"10.*/x64/"$1.exe" | sort -V | tail -n 1)"
    [[ -f "${found}" ]] || die "$1 is not installed." \
        "Fix: add the Windows 11 SDK in the Visual Studio Installer, or: winget install Microsoft.WindowsSDK.10.0.26100"
    echo "${found}"
}

# windows_path PATH prints PATH the way a Windows program reads it.
windows_path() { cygpath -aw "$1"; }

# native COMMAND... runs a Windows program without Git Bash rewriting its /options to paths.
native() { MSYS2_ARG_CONV_EXCL='*' "$@"; }

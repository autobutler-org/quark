#! /usr/bin/env bash
# cspell:words buildmode gcc msvcp objdump tsnetbridge vcruntime

set -euo pipefail

if [[ $# -ne 1 || "$1" == "-h" || "$1" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/check-windows-app.bash DIR

Checks a built Windows app, the directory holding quark.exe:

  - tsnetbridge.dll is the Go library with the log uploader compiled out, and not a stub,
    so remote access cannot go missing silently (#5677)
  - it is a release build
  - the Visual C++ runtime is beside quark.exe, because a new PC does not have it

Needs Go, and an objdump, which MinGW-w64 carries.
Exits 0 when clean, 1 naming the problem otherwise.
USAGE
    [[ $# -eq 1 ]] && exit 0
    exit 1
fi

die() {
    echo "Windows app check: $1" >&2
    exit 1
}

dir="$1"
dll="${dir}/tsnetbridge.dll"
for file in tsnetbridge.dll quark.exe msvcp140.dll vcruntime140.dll vcruntime140_1.dll; do
    [[ -f "${dir}/${file}" ]] || die "${dir}/${file} is missing. Build the app with 'make build/frontend/windows'."
done
# A debug Flutter build runs from a kernel blob instead of app.so.
if [[ ! -f "${dir}/data/app.so" || -f "${dir}/data/flutter_assets/kernel_blob.bin" ]]; then
    die "${dir} is not a release build. Unset FLUTTER_BUILD_MODE and build it again."
fi

for tool in go objdump; do
    command -v "${tool}" >/dev/null || die "${tool} is not on PATH. See docs/dev-onboarding.md for the Windows tools."
done
# Only a Go build carries this record.
info="$(go version -m "${dll}")" || die "${dll} is a stub, not the Go library."
for want in GOOS=windows GOARCH=amd64 -buildmode=c-shared -tags=ts_omit_logtail; do
    grep -qF -- "${want}" <<<"${info}" || die "${dll} was not built with ${want}."
done
# MinGW's own DLLs are not on anybody else's PC.
imports="$(objdump -p "${dll}" | sed -n 's/.*DLL Name: //p')"
if [[ -z "${imports}" ]] || grep -qi '^lib' <<<"${imports}"; then
    die "${dll} must import Windows' own DLLs only, but imports: ${imports//$'\n'/ }"
fi
echo "Windows app check: ${dir} is a release build with the Go tsnetbridge library"

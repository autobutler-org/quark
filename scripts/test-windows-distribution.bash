#! /usr/bin/env bash
# cspell:words cygpath dlib iscc makeappx msstore msvcp objdump signtool Squark tsnetbridge vcruntime

# Tests the scripts that sign, package and publish the Windows app with stubbed Windows
# tools, so they run on Linux too and never touch the network.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="${REPO_ROOT}/scripts"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-windows-dist.XXXXXX")"
trap 'rm -rf "${WORK_DIR:?}"' EXIT

# Secrets in the caller's shell or .env must not reach a case that expects none.
for name in $(compgen -e | grep -E '^(WINDOWS_|PARTNER_CENTER_|AZURE_)' || true); do unset "${name}"; done

export CALLS="${WORK_DIR}/calls" GITHUB_OUTPUT="${WORK_DIR}/output" GITHUB_ENV="${WORK_DIR}/env"
export RUNNER_TEMP="${WORK_DIR}/runner" OS=Windows_NT
mkdir -p "${WORK_DIR}/bin"
stub() {
    printf '#! /usr/bin/env bash\nprintf "%%s\\n" "%s $*" >>"${CALLS}"\n%s\n' "$1" "$2" >"${WORK_DIR}/bin/$1"
    chmod +x "${WORK_DIR}/bin/$1"
}
stub cygpath 'echo "$2"'
# Keeps the manifest it was given: pack /o /d DIR /p FILE.
stub makeappx 'cp "$4/AppxManifest.xml" "${CALLS}.manifest"; touch "$6"'
# Nothing is signed yet.
stub signtool '[[ "$1" != verify ]]'
stub iscc 'for a in "$@"; do case "$a" in /DOutputDir=*) d="${a#*=}" ;; /DOutputName=*) n="${a#*=}" ;; esac; done; touch "$d/$n.exe"'
stub msstore ''
stub curl 'exit 1'
stub go '[[ -z "${STUB_DLL:-}" ]] || exit 1; echo "GOOS=windows GOARCH=amd64 -buildmode=c-shared -tags=ts_omit_logtail"'
stub objdump 'echo "	DLL Name: ${IMPORTS:-KERNEL32.dll}"'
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

expect 0 'skipping the Microsoft Store' 'no secrets skips publishing' "${SCRIPTS}/windows-ci-signing.bash"
assert 'no secrets turns the Store off' grep -qx 'store=false' "${GITHUB_OUTPUT}"
assert 'no secrets turns signing off' grep -qx 'signing=false' "${GITHUB_OUTPUT}"
assert 'no secrets downloads nothing' not grep -q '^curl' "${CALLS}"

expect 1 'PARTNER_CENTER_SELLER_ID is not set' 'a half-configured Store fails' \
    env PARTNER_CENTER_TENANT_ID=t "${SCRIPTS}/windows-ci-signing.bash"
expect 1 'WINDOWS_SIGNING_ENDPOINT is not set' 'half-configured signing fails' \
    env WINDOWS_SIGNING_ACCOUNT=a "${SCRIPTS}/windows-ci-signing.bash"

identity=(WINDOWS_STORE_IDENTITY_NAME=123Autobutler.Quark WINDOWS_STORE_PUBLISHER=CN=AB-CD)
partner=(WINDOWS_STORE_PRODUCT_ID=9N PARTNER_CENTER_TENANT_ID=t PARTNER_CENTER_SELLER_ID=s
    PARTNER_CENTER_CLIENT_ID=c PARTNER_CENTER_CLIENT_SECRET=x)
expect 0 'skipping signing the installer' 'the Store alone is enough' \
    env "${identity[@]}" "${partner[@]}" "${SCRIPTS}/windows-ci-signing.bash"
assert 'its secrets turn the Store on' grep -qx 'store=true' "${GITHUB_OUTPUT}"

app="${WORK_DIR}/Release"
mkdir -p "${app}/data"
touch "${app}/quark.exe" "${app}/quark.lib" "${app}/data/app.so" \
    "${app}"/{tsnetbridge,msvcp140,vcruntime140,vcruntime140_1}.dll
check="${SCRIPTS}/check-windows-app.bash"
expect 0 'release build with the Go' 'a release bundle passes' "${check}" "${app}"
expect 1 'is a stub' 'a stub library fails' env STUB_DLL=1 "${check}" "${app}"
expect 1 'libwinpthread-1.dll' 'a library that needs a MinGW DLL fails' env IMPORTS=libwinpthread-1.dll "${check}" "${app}" # cspell:disable-line
expect 1 'tsnetbridge.dll is missing' 'a bundle with no library fails' "${check}" "${WORK_DIR}/bin"
mkdir "${app}/data/flutter_assets"
touch "${app}/data/flutter_assets/kernel_blob.bin"
expect 1 'not a release build' 'a debug bundle fails' "${check}" "${app}"
rm "${app}/data/flutter_assets/kernel_blob.bin"

package="${SCRIPTS}/windows-package.bash"
msix="${WORK_DIR}/out/quark.msix"
exe="${WORK_DIR}/out/quark-setup.exe"
expect 2 'Usage:' 'no arguments shows usage' "${package}"
expect 1 'requires Windows' 'packaging refuses another system' env OS= "${package}" check msix
expect 1 'is a stub' 'a stub library is never packaged' env STUB_DLL=1 "${package}" msix "${app}" 1.2.3 "${msix}"
expect 1 'is not X.Y.Z' 'a bad version fails' "${package}" msix "${app}" v1.2.3 "${msix}"
expect 1 'is not a publisher' 'a publisher that would break the manifest fails' \
    env 'WINDOWS_STORE_PUBLISHER=CN="x"' "${package}" msix "${app}" 1.2.3 "${msix}"

expect 0 "Built ${msix}" 'the Store package is written' env "${identity[@]}" "${package}" msix "${app}" 1.2.3 "${msix}"
assert 'the manifest carries the Store identity and version' grep -qF \
    '<Identity Name="123Autobutler.Quark" Publisher="CN=AB-CD" Version="1.2.3.0"' "${CALLS}.manifest"
assert 'the manifest has no placeholder left' not grep -q '="@' "${CALLS}.manifest"
assert 'the Store package is not signed' not grep -q '^signtool' "${CALLS}"

expect 1 'WINDOWS_SIGNING_ENDPOINT is not set' 'a signed installer needs an account' "${package}" installer "${app}" 1.2.3 "${exe}"
expect 0 "Built ${exe}" 'an unsigned installer needs none' "${package}" installer --unsigned "${app}" 1.2.3 "${exe}"
assert 'an unsigned installer is not signed' not grep -qE '^signtool|/DSign' "${CALLS}"

touch "${WORK_DIR}/dlib.dll"
expect 0 "Built ${exe}" 'a signed installer is written' env WINDOWS_SIGNING_ENDPOINT=https://e WINDOWS_SIGNING_ACCOUNT=a \
    WINDOWS_SIGNING_PROFILE=p "WINDOWS_SIGNING_DLIB=${WORK_DIR}/dlib.dll" "${package}" installer "${app}" 1.2.3 "${exe}"
assert 'the app is signed' grep -q '^signtool sign.*quark.exe$' "${CALLS}"
assert 'its libraries are signed' grep -q '^signtool sign.*tsnetbridge.dll$' "${CALLS}"
assert 'Inno Setup is told how to sign' grep -qF '/DSign /Squark=$q' "${CALLS}"

publish="${SCRIPTS}/windows-publish.bash"
expect 1 'WINDOWS_STORE_PRODUCT_ID is not set' 'publishing needs its credentials' "${publish}" "${msix}" 1.2.3
expect 1 'starts with 0' 'a 0.x version is not sent to the Store' env "${partner[@]}" "${publish}" "${msix}" 0.9.3
assert 'and the Store is not called' not grep -q '^msstore' "${CALLS}"
expect 0 'submit it in Partner Center' 'a release is uploaded' env "${partner[@]}" "${publish}" "${msix}" 1.2.3
assert 'as a draft' grep -q '^msstore publish.*--noCommit' "${CALLS}"

assert 'release.yml calls release-windows.yml' \
    grep -q 'uses: ./.github/workflows/release-windows.yml' "${REPO_ROOT}/.github/workflows/release.yml"

exit "${failures}"

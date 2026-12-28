#! /usr/bin/env bash

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/fetch-raw-samples-test.bash

Runs scripts/fetch-raw-samples.bash on a two-file corpus with a stand-in for
curl: samples from our registry, from the site in SOURCE.md, and with a wrong
checksum at either.
USAGE
    exit 0
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/fetch-raw-samples-test.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

sha256_of() {
    if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi | cut -d ' ' -f 1
}
SHA_ONE="$(printf one | sha256_of)"
SHA_TWO="$(printf two | sha256_of)"

# Serves ${WEB}/<last part of the URL>, and like curl fails when any is missing.
mkdir "${TMP_DIR}/bin"
cat > "${TMP_DIR}/bin/curl" <<'CURL'
#! /usr/bin/env bash
status=0
config=""
for arg in "$@"; do
    [[ "${previous:-}" == "--config" ]] && config="${arg}"
    previous="${arg}"
done
if [[ -z "${config}" ]]; then
    echo "${previous}" >> "${LOG}"
    cat "${WEB}/token" 2>/dev/null || exit 22
    exit 0
fi
while read -r key _ value; do
    value="${value#\"}"
    value="${value%\"}"
    if [[ "${key}" == "url" ]]; then
        url="${value}"
        echo "${url}" >> "${LOG}"
    elif [[ "${key}" == "output" ]]; then
        cp "${WEB}/${url##*/}" "${value}" 2>/dev/null || status=22
    fi
done < "${config}"
exit "${status}"
CURL
chmod +x "${TMP_DIR}/bin/curl"

# Starts a case in a directory of its own: nothing fetched, and nothing served.
new_case() {
    NAME="$1"
    CASE_DIR="$(mktemp -d "${TMP_DIR}/case.XXXXXX")"
    CORPUS="${CASE_DIR}/internal/photos/testdata/formats"
    export WEB="${CASE_DIR}/web" LOG="${CASE_DIR}/requests"
    mkdir -p "${CASE_DIR}/scripts" "${WEB}" "${CORPUS}"
    cp "${REPO_ROOT}/scripts/fetch-raw-samples.bash" "${CASE_DIR}/scripts/"
    cat > "${CORPUS}/SOURCE.md" <<MD
| \`png/photo.png\` | tool | generated | CC0-1.0 | 3 | \`${SHA_ONE}\` |
| \`raw/one.nef\` | One | <https://site.test/one%20(3:2).NEF> | CC0-1.0 | 3 | \`${SHA_ONE}\` |
| \`raw/two.cr2\` | Two | <https://site.test/two.CR2> | CC0-1.0 | 3 | \`${SHA_TWO}\` |
MD
}

token() { echo '{"token":"anonymous"}' > "${WEB}/token"; }
registry() { printf '%s' "$2" > "${WEB}/sha256:$1"; }
site() { printf '%s' "$2" > "${WEB}/$1"; }

fail() {
    echo "FAIL [${NAME}]: $1" >&2
    cat "${CASE_DIR}/output" "${LOG}" >&2
    exit 1
}

# check <want: ok|error> <requests to the site> <requests for blobs>
check() {
    local want="$1" from_site="$2" blobs="$3" got=ok
    : > "${LOG}"
    PATH="${TMP_DIR}/bin:${PATH}" "${CASE_DIR}/scripts/fetch-raw-samples.bash" >"${CASE_DIR}/output" 2>&1 || got=error
    [[ "${got}" == "${want}" ]] || fail "result ${got}, want ${want}"
    [[ "$(grep -c '^https://site.test/' "${LOG}")" == "${from_site}" ]] || fail "want ${from_site} requests to the site"
    [[ "$(grep -c '^https://ghcr.io/v2/.*/blobs/sha256:' "${LOG}")" == "${blobs}" ]] || fail "want ${blobs} blob requests"
    if [[ "${want}" == ok ]]; then
        [[ "$(cat "${CORPUS}/raw/one.nef") $(cat "${CORPUS}/raw/two.cr2")" == "one two" ]] || fail "wrong samples in place"
    fi
    echo "PASS [${NAME}]"
}

new_case "registry has every sample"
token
registry "${SHA_ONE}" one
registry "${SHA_TWO}" two
check ok 0 2
NAME="samples in place are kept"
check ok 0 0
[[ ! -s "${LOG}" ]] || fail "want no request at all"

new_case "site has what the registry lacks"
token
registry "${SHA_ONE}" one
site two.CR2 two
check ok 1 2

new_case "registry is unreachable"
site "one%20(3:2).NEF" one
site two.CR2 two
check ok 2 0

new_case "wrong checksum from the registry goes to the site"
token
registry "${SHA_ONE}" bad
registry "${SHA_TWO}" two
site "one%20(3:2).NEF" one
check ok 1 2

new_case "wrong checksum from the site fails"
token
site "one%20(3:2).NEF" one
site two.CR2 bad
check error 2 2
[[ ! -e "${CORPUS}/raw/two.cr2" ]] || fail "the file was kept"

new_case "sample found nowhere fails"
token
registry "${SHA_ONE}" one
registry "${SHA_TWO}" bad
check error 1 2
grep -q "could not download raw/two.cr2" "${CASE_DIR}/output" || fail "the error does not name it"

echo "fetch-raw-samples tests OK"

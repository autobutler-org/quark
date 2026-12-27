#! /usr/bin/env bash
# Runs remove.bash against scratch directories, with a sudo stub so it needs no root.

set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/remove.bash"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/remove-microsoft-apt-feed-test.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

mkdir "${TMP_DIR}/bin"
printf '#! /usr/bin/env bash\nexec "$@"\n' > "${TMP_DIR}/bin/sudo"
chmod +x "${TMP_DIR}/bin/sudo"
export PATH="${TMP_DIR}/bin:${PATH}"

# expect <case> <directory> <files left, space separated>
expect() {
    local -r name="$1" dir="$2" want="$3"
    local got
    if ! "${SCRIPT}" "${dir}"; then
        echo "FAIL [${name}]: the script failed" >&2
        exit 1
    fi
    got="$(ls "${dir}" 2>/dev/null | xargs || true)"
    if [[ "${got}" != "${want}" ]]; then
        echo "FAIL [${name}]: files left '${got}', want '${want}'" >&2
        exit 1
    fi
    echo "PASS [${name}]"
}

readonly UBUNTU='deb http://archive.ubuntu.com/ubuntu noble main'
readonly MICROSOFT='https://packages.microsoft.com/ubuntu/24.04/prod'

mkdir "${TMP_DIR}/with-feed" "${TMP_DIR}/without-feed" "${TMP_DIR}/empty"
echo "${UBUNTU}" | tee "${TMP_DIR}/with-feed/ubuntu.list" > "${TMP_DIR}/without-feed/ubuntu.list"
echo "deb ${MICROSOFT} noble main" > "${TMP_DIR}/with-feed/microsoft-prod.list"
printf 'Types: deb\nURIs: %s\n' "${MICROSOFT}" > "${TMP_DIR}/with-feed/azure cli.sources"

expect "removes every file naming the feed" "${TMP_DIR}/with-feed" "ubuntu.list"
expect "succeeds without the feed" "${TMP_DIR}/without-feed" "ubuntu.list"
expect "succeeds on an empty directory" "${TMP_DIR}/empty" ""
expect "succeeds without the directory" "${TMP_DIR}/missing" ""

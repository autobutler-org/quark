#! /usr/bin/env bash

# Proves scripts/backend-race-shard.bash gives every package, and every test of a
# split package, to exactly one shard, and that a failing test binary fails the shard.

set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/backend-race-shard.bash"
MODULE=github.com/autobutler-org/quark

FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/backend-race-shard-test.XXXXXX")"
trap 'rm -rf "${FIXTURE}"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

packages="$(printf "${MODULE}/%s\n" internal/photos internal/chat internal/files pkg/backup \
    internal/photos/sub not/in/the/weights)"

seen="$(for i in 0 1 2; do "${SCRIPT}" 3 "${i}" <<<"${packages}"; done | sort | uniq -c | awk '{ print $1, $2 }')"
for package in ${packages}; do
    want=1
    if [[ "${package}" =~ /(internal/photos|internal/files|pkg/backup)$ ]]; then want=3; fi
    grep -qx "${want} ${package}" <<<"${seen}" || fail "${package} is not in ${want} shard(s): ${seen}"
done

"${SCRIPT}" check 3 <<<"${packages}" >/dev/null || fail "check refused a complete split"

# Dropping a package from the split has to fail the check.
mkdir "${FIXTURE}/broken"
cp "$(dirname "${SCRIPT}")/backend-race-weights.txt" "${FIXTURE}/broken/"
# shellcheck disable=SC2016 # an awk field, not a shell variable
sed 's/if (least == index_) print \$2/if (least == index_ \&\& $2 !~ "chat") print $2/' "${SCRIPT}" >"${FIXTURE}/broken/shard.bash"
if bash "${FIXTURE}/broken/shard.bash" check 3 <<<"${packages}" 2>"${FIXTURE}/err"; then
    fail "check passed with internal/chat in no shard"
fi
grep -q "< ${MODULE}/internal/chat" "${FIXTURE}/err" || fail "check did not name the missing package"

for bad in "3 3" "0 0" "3 x" "3"; do
    # shellcheck disable=SC2086 # split into arguments on purpose
    if "${SCRIPT}" ${bad} <<<"${packages}" >/dev/null 2>&1; then fail "accepted shard '${bad}'"; fi
done
if "${SCRIPT}" 3 0 </dev/null >/dev/null 2>&1; then fail "accepted an empty package list"; fi

# A stand-in test binary: lists seven tests, or echoes its arguments and exits 7.
cat >"${FIXTURE}/fake.test" <<'FAKE'
#! /usr/bin/env bash
if [[ "$1" == -test.list=. ]]; then printf 'Test%s\n' A B C D E F G; else echo "$@"; exit 7; fi
FAKE
chmod +x "${FIXTURE}/fake.test"
mkdir -p "${FIXTURE}/internal/photos" "${FIXTURE}/internal/chat"

run_fake() {
    local status=0
    (cd "${FIXTURE}/internal/$1" && TOTAL_SHARDS=3 SHARD_INDEX="$2" "${SCRIPT}" exec "${FIXTURE}/fake.test" -test.v) || status=$?
    [[ "${status}" -eq 7 ]] || fail "exec returned ${status}, not the binary's 7"
}
[[ "$(run_fake photos 0)" == '-test.v -test.run=^(TestA|TestD|TestG)$' ]] || fail "wrong tests in shard 0"
[[ "$(run_fake photos 1)" == '-test.v -test.run=^(TestB|TestE)$' ]] || fail "wrong tests in shard 1"
[[ "$(run_fake photos 2)" == '-test.v -test.run=^(TestC|TestF)$' ]] || fail "wrong tests in shard 2"
[[ "$(run_fake chat 1)" == '-test.v' ]] || fail "an unsplit package did not run whole"

echo "backend-race-shard-test: ok"

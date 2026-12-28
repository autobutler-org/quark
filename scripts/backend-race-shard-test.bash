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
    if [[ "${package}" == */internal/photos ]]; then want=3; fi
    grep -qx "${want} ${package}" <<<"${seen}" || fail "${package} is not in ${want} shard(s): ${seen}"
done

"${SCRIPT}" check 3 <<<"${packages}" >/dev/null || fail "check refused a complete split"

# Dropping a package from the split has to fail the check.
mkdir -p "${FIXTURE}/broken/scripts"
cp "$(dirname "${SCRIPT}")/backend-race-weights.txt" "${FIXTURE}/broken/scripts/"
# shellcheck disable=SC2016 # an awk field, not a shell variable
sed 's/if (least == index_) print \$2/if (least == index_ \&\& $2 !~ "chat") print $2/' "${SCRIPT}" >"${FIXTURE}/broken/scripts/shard.bash"
if bash "${FIXTURE}/broken/scripts/shard.bash" check 3 <<<"${packages}" 2>"${FIXTURE}/err"; then
    fail "check passed with internal/chat in no shard"
fi
grep -q "< ${MODULE}/internal/chat" "${FIXTURE}/err" || fail "check did not name the missing package"

for bad in "3 3" "0 0" "3 x" "3"; do
    # shellcheck disable=SC2086 # split into arguments on purpose
    if "${SCRIPT}" ${bad} <<<"${packages}" >/dev/null 2>&1; then fail "accepted shard '${bad}'"; fi
done
if "${SCRIPT}" 3 0 </dev/null >/dev/null 2>&1; then fail "accepted an empty package list"; fi

# A stand-in test binary: lists seven tests, or prints the tests it is asked to run, writes a
# coverage profile when asked, and fails with 7 when it runs TestG.
cat >"${FIXTURE}/fake.test" <<'FAKE'
#! /usr/bin/env bash
if [[ "$1" == -test.list=. ]]; then
    if [[ ! "${PWD}" == */empty ]]; then printf 'Test%s\n' A B C D E F G; fi
    exit
fi
echo "$@" | sed 's/-test.coverprofile=[^ ]* //'
for arg; do
    case "${arg}" in -test.coverprofile=*) printf 'mode: set\n%s\n' "${!#}" >"${arg#*=}" ;; esac
done
if [[ "$*" != *-test.run=* || "$*" == *TestG* ]]; then exit 7; fi
FAKE
chmod +x "${FIXTURE}/fake.test"
mkdir -p "${FIXTURE}/scripts" "${FIXTURE}/internal/"{photos,quick,slow,empty}
cp "${SCRIPT}" "${FIXTURE}/scripts/"
cat >"${FIXTURE}/scripts/backend-race-weights.txt" <<'W'
# seconds and package
60 internal/slow
60 internal/empty
W

# run_fake PACKAGE SHARD STATUS [ARG...]: runs the stand-in as that package's tests
run_fake() {
    local package="$1" shard="$2" want="$3" status=0
    shift 3
    (cd "${FIXTURE}/internal/${package}" && TOTAL_SHARDS=3 SHARD_INDEX="${shard}" \
        "${FIXTURE}/scripts/backend-race-shard.bash" exec "${FIXTURE}/fake.test" -test.v "$@") || status=$?
    [[ "${status}" -eq "${want}" ]] || fail "exec of ${package} returned ${status}, not ${want}"
}
ran() { grep -o 'Test[A-Z]' | sort | tr -d '\n'; }

[[ "$(run_fake photos 0 7 | ran)" == TestATestDTestG ]] || fail "wrong tests in shard 0"
[[ "$(run_fake photos 1 0 | ran)" == TestBTestE ]] || fail "wrong tests in shard 1"
[[ "$(run_fake photos 2 0 | ran)" == TestCTestF ]] || fail "wrong tests in shard 2"
[[ "$(run_fake quick 1 7)" == '-test.v' ]] || fail "a quick package did not run whole"

# A slow package runs each test once, in four processes, and keeps the coverage of all of them.
slow="$(run_fake slow 1 7 "-test.coverprofile=${FIXTURE}/cover")"
[[ "$(ran <<<"${slow}")" == TestATestBTestCTestDTestETestFTestG ]] || fail "a slow package's tests did not run once each: ${slow}"
[[ "$(wc -l <<<"${slow}" | tr -d ' ')" -eq 4 ]] || fail "a slow package did not run in four processes: ${slow}"
[[ "$(ran <"${FIXTURE}/cover")" == TestATestBTestCTestDTestETestFTestG ]] || fail "coverage of some processes is missing"
[[ "$(grep -c '^mode:' "${FIXTURE}/cover")" -eq 1 ]] || fail "the coverage profile has more than one mode line"

# Finding no tests must fail, or a mistake here would skip a package without a word.
run_fake empty 1 1 2>/dev/null

echo "backend-race-shard-test: ok"

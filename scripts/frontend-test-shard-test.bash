#! /usr/bin/env bash

# Proves scripts/frontend-test-shard.bash runs every file of a shard in exactly one of
# its parallel parts, and that a failing part fails the run and is named with its output.

set -euo pipefail

SOURCE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/frontend-test-shard.bash"

FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/frontend-test-shard-test.XXXXXX")"
trap 'rm -rf "${FIXTURE}"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# The script works on the repository it sits in, so give it a small one of its own.
mkdir -p "${FIXTURE}/scripts" "${FIXTURE}/test/sub" "${FIXTURE}/packages/pkg/test" "${FIXTURE}/bin"
cp "${SOURCE}" "${FIXTURE}/scripts/"
SCRIPT="${FIXTURE}/scripts/frontend-test-shard.bash"
touch "${FIXTURE}"/test/{a,b,c,d,e,f}_test.dart "${FIXTURE}"/test/sub/{g,h,i,j,k}_test.dart
touch "${FIXTURE}"/packages/pkg/test/{x,y}_test.dart

# A stand-in flutter: logs its arguments, sets up under build/ as the real one does,
# waits for EXPECT_RUNNING processes to be past that, and fails when handed FAIL_ON.
cat >"${FIXTURE}/bin/flutter" <<'FAKE'
#! /usr/bin/env bash
echo "$*" >>"${FLUTTER_LOG}"
mkdir -p build/unit_test_assets
mkdir build/setting-up || { echo "two processes set up at once"; exit 1; }
sleep 0.1
rmdir build/setting-up
touch build/unit_test_assets/NativeAssetsManifest.json
sleep 0.3
if [[ -d build/setting-up ]]; then echo "ran while another process set up"; exit 1; fi
if [[ -n "${EXPECT_RUNNING:-}" ]]; then
    touch "${RUNNING}/$$"
    for _ in {1..50}; do
        [[ "$(find "${RUNNING}" -type f | wc -l)" -ge "${EXPECT_RUNNING}" ]] && break
        sleep 0.1
    done
    [[ "$(find "${RUNNING}" -type f | wc -l)" -ge "${EXPECT_RUNNING}" ]] || { echo "ran alone"; exit 1; }
fi
echo "ran $*"
if [[ -n "${FAIL_ON:-}" && "$*" == *"${FAIL_ON}"* ]]; then echo "boom in ${FAIL_ON}"; exit 1; fi
FAKE
chmod +x "${FIXTURE}/bin/flutter"
export PATH="${FIXTURE}/bin:${PATH}" FLUTTER_LOG="${FIXTURE}/log"

ran_files() { tr ' ' '\n' <"${FLUTTER_LOG}" | grep '^test/' | LC_ALL=C sort; }

for parts in 1 2 3 4; do
    : >"${FLUTTER_LOG}"
    for index in 0 1; do "${SCRIPT}" run app 2 "${index}" "${parts}" >/dev/null; done
    diff <(cd "${FIXTURE}" && find test -name '*_test.dart' | LC_ALL=C sort) <(ran_files) ||
        fail "${parts} part(s) did not run every file exactly once"
done

# The parts run side by side, and flutter's own arguments reach each.
mkdir "${FIXTURE}/running"
: >"${FLUTTER_LOG}"
RUNNING="${FIXTURE}/running" EXPECT_RUNNING=3 "${SCRIPT}" run app 1 0 3 --concurrency=2 >"${FIXTURE}/out" ||
    fail "three parts did not run side by side: $(cat "${FIXTURE}/out")"
[[ "$(grep -c '^test --concurrency=2 test/' "${FLUTTER_LOG}")" -eq 3 ]] || fail "flutter arguments were dropped"

# `flutter test` with no files runs the whole suite, so an empty part must not start.
: >"${FLUTTER_LOG}"
"${SCRIPT}" run pkg 1 0 4 >/dev/null
[[ "$(ran_files)" == $'test/x_test.dart\ntest/y_test.dart' ]] || fail "empty parts ran files"
[[ "$(wc -l <"${FLUTTER_LOG}")" -eq 2 ]] || fail "an empty part started flutter"

# a is in part 1, which streams; b is in part 2, which is printed when it ends.
for want in "1 test/a_test.dart" "2 test/b_test.dart"; do
    part="${want%% *}" file="${want#* }"
    if FAIL_ON="${file}" "${SCRIPT}" run app 1 0 3 >"${FIXTURE}/out" 2>&1; then
        fail "a failure in part ${part} passed"
    fi
    grep -q "boom in ${file}" "${FIXTURE}/out" || fail "part ${part}'s output is missing"
    grep -q "error: app part(s) ${part} of 3 failed" "${FIXTURE}/out" || fail "part ${part} is not named"
    [[ "$(grep -c '^ran test test/' "${FIXTURE}/out")" -eq 3 ]] || fail "a failure hid another part's output"
done

[[ "$("${SCRIPT}" jobs 3)" == 3 ]] || fail "jobs did not keep an explicit count"
[[ "$("${SCRIPT}" jobs auto)" =~ ^[12]$ ]] || fail "jobs auto is not 1 or 2"
for want in "4 16000000 2" "8 32000000 2" "8 16000000 2" "8 12582912 2" "4 10485760 2" "2 8000000 1" "1 1000000 1" "64 256000000 2"; do
    read -r cores kib jobs <<<"${want}"
    [[ "$("${SCRIPT}" jobs auto "${cores}" "${kib}")" == "${jobs}" ]] || fail "wrong job count for ${cores} CPUs, ${kib} KiB"
done

for bad in "run app 2 2 1" "run app 1 0 0" "run app 1 0 x" "run nope 1 0 1" "run app" "jobs 0" "jobs x" "3 3" "3"; do
    # shellcheck disable=SC2086 # split into arguments on purpose
    if "${SCRIPT}" ${bad} >/dev/null 2>&1; then fail "accepted '${bad}'"; fi
done

echo "frontend-test-shard-test: ok"

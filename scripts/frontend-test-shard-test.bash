#! /usr/bin/env bash

# Proves scripts/frontend-test-shard.bash puts every test file in exactly one entry file,
# keeps a file's neighbors when another is added, and cleans up after itself.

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
WEIGHTS="${FIXTURE}/scripts/frontend-test-weights.txt"
echo "# <weight> <suite> <entry file>" >"${WEIGHTS}"
SCRIPT="${FIXTURE}/scripts/frontend-test-shard.bash"
for n in {1..120}; do touch "${FIXTURE}/test/a${n}_test.dart" "${FIXTURE}/test/sub/b${n}_test.dart"; done
mkdir "${FIXTURE}/test/support"
touch "${FIXTURE}/test/flutter_test_config.dart" "${FIXTURE}/test/support/reset_app_state.dart"
touch "${FIXTURE}"/packages/pkg/test/{x,y}_test.dart

# A stand-in flutter: logs its flags, then each entry file it is given with the test
# files that entry imports and runs, and fails when one is FAIL_ON.
cat >"${FIXTURE}/bin/flutter" <<'FAKE'
#! /usr/bin/env bash
for arg in "$@"; do
    if [[ "${arg}" != *_test.dart ]]; then echo "flag ${arg}" >>"${FLUTTER_LOG}"; continue; fi
    imports="$(sed -nE "s|^import '(\.\./\.\./test/.*)' as (t[0-9]+);$|\1 \2|p" "${arg}")"
    # A group on one line, or over four with the reset in it.
    groups="$(tr '\n' ' ' <"${arg}" | sed -E 's/  group/\
  group/g' | sed -nE "s/^  group\('(test[^']*)', (\(\) \{     tearDownAll\(resetAppState\);     )?(t[0-9]+)\.main.*/..\/..\/\1 \3/p")"
    if [[ -f test/support/reset_app_state.dart ]]; then
        [[ "$(grep -c 'tearDownAll(resetAppState)' "${arg}")" -eq "$(wc -l <<<"${imports}")" ]] || { echo "${arg} skips a reset"; exit 1; }
    fi
    [[ -n "${imports}" && "${imports}" == "${groups}" ]] || { echo "${arg} does not run what it imports"; exit 1; }
    while read -r file _; do
        [[ -f "$(dirname "${arg}")/${file}" ]] || { echo "${arg} imports a missing ${file}"; exit 1; }
        echo "$(basename "${arg}") ${file#../../}" >>"${FLUTTER_LOG}"
    done <<<"${imports}"
    [[ ! -f test/flutter_test_config.dart || -f "$(dirname "${arg}")/flutter_test_config.dart" ]] || { echo "no config"; exit 1; }
    if [[ -n "${FAIL_ON:-}" && "${imports}" == *"${FAIL_ON}"* ]]; then echo "boom in ${FAIL_ON}"; exit 1; fi
done
FAKE
chmod +x "${FIXTURE}/bin/flutter"
export PATH="${FIXTURE}/bin:${PATH}" FLUTTER_LOG="${FIXTURE}/log"

all_files() { (cd "${FIXTURE}" && find test -name '*_test.dart' | LC_ALL=C sort); }
# Runs the app in $1 shards and prints "<entry file> <test file>" for each file run.
grouping() {
    local index
    : >"${FLUTTER_LOG}"
    for ((index = 0; index < $1; index++)); do
        "${SCRIPT}" run app "$1" "${index}" --concurrency=2 >"${FIXTURE}/out" || fail "a run failed: $(cat "${FIXTURE}/out")"
    done
    grep -v '^flag ' "${FLUTTER_LOG}" | LC_ALL=C sort
}

whole="$(grouping 1)"
grep -q '^flag --concurrency=2$' "${FLUTTER_LOG}" || fail "flutter arguments were dropped"
diff <(all_files) <(cut -d ' ' -f 2 <<<"${whole}" | LC_ALL=C sort) || fail "the suite did not run every file exactly once"
[[ "$(cut -d ' ' -f 1 <<<"${whole}" | uniq | wc -l)" -lt 60 ]] || fail "the files were not grouped"
[[ "$(grouping 3)" == "${whole}" ]] || fail "three shards group the files differently from one run"
[[ ! -e "${FIXTURE}/.dart_tool/test_entries" ]] || fail "the entry files were left behind"

# Another seed is another grouping of the same files.
seeded="$(FRONTEND_TEST_SEED=1 grouping 1)"
[[ "${seeded}" != "${whole}" ]] || fail "a seed did not regroup the files"
diff <(all_files) <(cut -d ' ' -f 2 <<<"${seeded}" | LC_ALL=C sort) || fail "a seeded run did not run every file exactly once"

# An entry file as slow as all others together fills a shard, and a shard starts with its slowest.
{ echo "39 app 7" && for entry in {0..6} {8..39}; do echo "1 app ${entry}"; done; } >>"${WEIGHTS}"
[[ "$(grouping 3)" == "${whole}" ]] || fail "weights moved a file to another entry file"
for shard in "0 1" "1 39"; do
    read -r index want <<<"${shard}"
    : >"${FLUTTER_LOG}"
    "${SCRIPT}" run app 2 "${index}" >/dev/null
    have="$(grep '^entry_' "${FLUTTER_LOG}" | cut -d ' ' -f 1 | uniq | wc -l | tr -d ' ')"
    [[ "${have}" -eq "${want}" ]] || fail "shard ${index} has ${have} entry files, not ${want}"
done
: >"${FLUTTER_LOG}"
"${SCRIPT}" run app 1 0 >/dev/null
[[ "$(grep -m 1 '^entry_' "${FLUTTER_LOG}")" == entry_007_test.dart* ]] || fail "the slowest entry file does not start first"

# Adding a file leaves every other file where it was.
touch "${FIXTURE}/test/added_test.dart"
[[ "$(grouping 1 | grep -v ' test/added_test.dart$')" == "${whole}" ]] || fail "adding a file regrouped others"

echo "@TestOn('browser')" >"${FIXTURE}/test/web_test.dart"
if grep -q ' test/web_test.dart$' <<<"$(grouping 1)"; then fail "a browser-only test is run outside a browser"; fi
rm "${FIXTURE}/test/web_test.dart"

# `flutter test` with no files runs the whole suite, so an empty shard must not start it.
: >"${FLUTTER_LOG}"
for index in {0..8}; do "${SCRIPT}" run pkg 9 "${index}" >/dev/null; done
[[ "$(grep -c '_test.dart$' "${FLUTTER_LOG}")" -eq 2 ]] || fail "nine shards did not run the two files once"
[[ "$(grep -c '^flag test$' "${FLUTTER_LOG}")" -le 2 ]] || fail "empty shards started flutter"

if FAIL_ON=test/sub/b7_test.dart "${SCRIPT}" run app 1 0 >"${FIXTURE}/out" 2>&1; then fail "a failing test passed"; fi
grep -q "boom in test/sub/b7_test.dart" "${FIXTURE}/out" || fail "the failure's output is missing"
[[ ! -e "${FIXTURE}/.dart_tool/test_entries" ]] || fail "a failed run left its entry files behind"

[[ "$("${SCRIPT}" jobs 3)" == 3 ]] || fail "jobs did not keep an explicit count"
[[ "$("${SCRIPT}" jobs auto)" =~ ^[12]$ ]] || fail "jobs auto is not 1 or 2"
for want in "4 16000000 2" "8 32000000 2" "8 16000000 2" "8 12582912 2" "4 10485760 2" "2 8000000 1" "1 1000000 1" "64 256000000 2"; do
    read -r cores kib jobs <<<"${want}"
    [[ "$("${SCRIPT}" jobs auto "${cores}" "${kib}")" == "${jobs}" ]] || fail "wrong job count for ${cores} CPUs, ${kib} KiB"
done

for bad in "run app 2 2" "run nope 1 0" "run app" "jobs 0" "jobs x" "3 3" "3"; do
    # shellcheck disable=SC2086 # split into arguments on purpose
    if "${SCRIPT}" ${bad} >/dev/null 2>&1; then fail "accepted '${bad}'"; fi
done

echo "frontend-test-shard-test: ok"

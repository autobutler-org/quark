#! /usr/bin/env bash

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/frontend-test-shard.bash TOTAL_SHARDS SHARD_INDEX [PACKAGE]
       scripts/frontend-test-shard.bash run SUITE TOTAL_SHARDS SHARD_INDEX [FLUTTER_ARG...]
       scripts/frontend-test-shard.bash jobs auto|N
       scripts/frontend-test-shard.bash check [WORKFLOW]

Splits a suite, the app's or one package's (every test/**/*_test.dart
but those marked @TestOn('browser')), by file.

  TOTAL_SHARDS SHARD_INDEX  Print the test files of one shard, one per line.
                            SHARD_INDEX is 0-based.
  PACKAGE                   A directory under packages/ to split instead of the
                            app. Its paths are relative to that directory.
  run                       Run one shard of SUITE ("app" or a package). Each
                            `flutter test` file is an entry file that imports
                            about 25 test files, so they share one compile and
                            one process (#5770). A test's name starts with the
                            path of its file; `flutter test <path>` runs that
                            file alone. Each entry file goes to the shard with
                            the least time so far, slowest first, by
                            scripts/frontend-test-weights.txt.
  jobs                      Print how many suites to run at once: N, or for
                            "auto" what this machine's CPUs and memory fit, one
                            per 2 CPUs and per 5 GB, at most 2.
  check [WORKFLOW]          Read the TOTAL_SHARDS=<n> SHARD_INDEX=<i> legs of
                            each split suite out of WORKFLOW (default
                            .github/workflows/test.yml) and fail unless they
                            are indexes 0..n-1 of one n, once each, and their
                            entry files together run the whole suite with
                            nothing missing and nothing twice. Then fail unless
                            the legs run every package with a test/ directory
                            once.

A file's path decides its entry file, so adding a test file moves no other.
FRONTEND_TEST_SEED=<n> (default 0) deals the files into other entry files, in
another order. Run a suite with a few seeds to find a test that depends on its
neighbors.

`flutter test --total-shards` splits the tests inside each file instead, so
every shard still compiles and loads every file (#3075). `make
test/unit/frontend/app TOTAL_SHARDS=<n> SHARD_INDEX=<i>` and `make
test/unit/frontend/packages/quark_widgets TOTAL_SHARDS=<n> SHARD_INDEX=<i>`
run this script's slice instead.
USAGE
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

# The suites the Makefile can split: "app" is the app, any other a package.
SPLIT_SUITES="app quark_widgets"

# Where a run's entry files go, below the suite's directory. Git ignores .dart_tool, and
# the analyzer and the formatter skip a directory whose name starts with a dot.
ENTRY_DIR=.dart_tool/test_entries

suite_dir() {
    if [[ "$1" == app ]]; then echo .; else echo "packages/$1"; fi
}

suite_target() {
    if [[ "$1" == app ]]; then echo test/unit/frontend/app; else echo "test/unit/frontend/packages/$1"; fi
}

# A browser-only test imports libraries the VM lacks, so it would stop its whole entry file
# from compiling. `make test/unit/frontend/browser` runs those. grep -L's exit code differs
# between GNU and BSD.
list_files() {
    (cd "$(suite_dir "$1")" &&
        { grep -rL --include='*_test.dart' "^@TestOn('browser')" test || true; } | LC_ALL=C sort)
}

# "<weight> <suite> <entry file>" lines, the time each entry file takes.
WEIGHTS=scripts/frontend-test-weights.txt

# Entry files a suite is dealt over, about 25 test files each. A fixed number: one that
# followed the file count would regroup the suite when a test file is added.
entry_count() {
    case "$1" in
    app) echo 40 ;;
    quark_widgets) echo 20 ;;
    *) echo 2 ;;
    esac
}

# Prints "<entry><TAB><test file>" for shard $3 of $2, slowest entry first, in the order
# an entry runs them. A file's entry is a hash of its path, so it depends on no other file,
# nor on the shards, and a group that passes on a laptop is the group CI runs. The weights
# only decide which shard runs an entry, so stale ones cost time and nothing else.
shard_entries() {
    list_files "$1" | awk -v suite="$1" -v total="$2" -v index_="$3" -v entries="$(entry_count "$1")" \
        -v seed="${FRONTEND_TEST_SEED:-0}" '
        function deal(turn, i, slowest, least) {
            for (i = 0; i < entries; i++) if (!(i in weight)) weight[i] = known ? sum / known : 1
            for (turn = 0; turn < entries; turn++) {
                slowest = -1
                for (i = 0; i < entries; i++)
                    if (!(i in shard) && (slowest < 0 || weight[i] > weight[slowest])) slowest = i
                least = 0
                for (i = 1; i < total; i++) if (load[i] + 0 < load[least] + 0) least = i
                load[least] += weight[slowest]
                shard[slowest] = least
                place[slowest] = turn
            }
        }
        BEGIN {
            for (i = 32; i < 127; i++) code[sprintf("%c", i)] = i
        }
        NR == FNR {
            if ($2 == suite && $1 + 0 > 0) { weight[$3 + 0] = $1; sum += $1; known++ }
            next
        }
        FNR == 1 { deal() }
        {
            hash = 0
            for (i = 1; i <= length($0); i++) {
                hash = (hash * (257 + 2 * seed) + code[substr($0, i, 1)]) % 2147483647
            }
            entry = hash % entries
            if (shard[entry] == index_) printf "%d\t%d\t%d\t%s\n", place[entry], entry, hash, $0
        }' "${WEIGHTS}" - | LC_ALL=C sort -k 1,1n -k 3,3n -k 4,4 | cut -f 2,4
}

shard_files() {
    shard_entries "$@" | cut -f 2
}

require_shard() {
    if [[ ! "${1:-}" =~ ^[1-9][0-9]*$ || ! "${2:-}" =~ ^[0-9]+$ || "$2" -ge "$1" ]]; then
        echo "error: need TOTAL_SHARDS >= 1 and 0 <= SHARD_INDEX < TOTAL_SHARDS, got '${1:-}' '${2:-}'." >&2
        echo "  Example: scripts/frontend-test-shard.bash 3 0" >&2
        exit 1
    fi
}

require_suite() {
    if [[ ! -d "$(suite_dir "$1")/test" ]]; then
        echo "error: packages/$1 has no test/ directory to split." >&2
        exit 1
    fi
}

# cspell:ignore memsize getconf NPROCESSORS ONLN
# Memory this process may use, in KiB: the machine's, or a container's lower limit.
memory_kib() {
    if [[ ! -r /proc/meminfo ]]; then
        echo "$(($(sysctl -n hw.memsize) / 1024))"
        return
    fi
    local kib limit
    kib="$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)"
    limit="$(cat /sys/fs/cgroup/memory.max 2>/dev/null || true)"
    if [[ "${limit}" =~ ^[0-9]+$ && $((limit / 1024)) -lt "${kib}" ]]; then kib="$((limit / 1024))"; fi
    echo "${kib}"
}

# jobs auto [CORES KIB]: the last two stand in for this machine's in the tests.
jobs_for() {
    if [[ "$1" != auto ]]; then
        if [[ ! "$1" =~ ^[1-9][0-9]*$ ]]; then
            echo "error: need a job count of 1 or more, or 'auto', got '$1'." >&2
            exit 1
        fi
        echo "$1"
        return
    fi
    local cores="${2:-$(getconf _NPROCESSORS_ONLN)}" kib="${3:-$(memory_kib)}"
    local jobs="$((cores / 2))" fit="$((kib / 5000000))"
    if ((fit < jobs)); then jobs="${fit}"; fi
    # On 8 CPUs and 16 GB, 3 were no faster for the app and 4 ran out of memory (#5666).
    if ((jobs > 2)); then jobs=2; fi
    if ((jobs < 1)); then jobs=1; fi
    echo "${jobs}"
}

# Writes shard $3 of $2's entry files into $4, a directory two levels below the suite's.
# Each imports its test files and runs them in groups named after them, so the app is
# compiled once per entry file and not once per test file (#5770).
write_entries() {
    local suite="$1" total="$2" index="$3" dir="$4"
    mkdir -p "${dir}"
    # Flutter looks for this file from the test file upward, and would miss the one in test/.
    if [[ -f "$(suite_dir "${suite}")/test/flutter_test_config.dart" ]]; then
        echo "export '../../test/flutter_test_config.dart';" >"${dir}/flutter_test_config.dart"
    fi
    # The app's files share its singletons, so its entry files put them back after each.
    local reset=""
    if [[ -f "$(suite_dir "${suite}")/test/support/reset_app_state.dart" ]]; then reset=1; fi
    shard_entries "${suite}" "${total}" "${index}" | awk -v reset="${reset}" -F '\t' -v dir="${dir}" '
        function finish() {
            if (out == "") return
            if (reset) print "import '"'../../test/support/reset_app_state.dart'"';" >out
            printf "\nvoid main() {\n%s}\n", calls >out
            close(out)
        }
        NR == 1 || $1 != entry {
            finish()
            entry = $1; calls = ""; n = 0
            out = sprintf("%s/entry_%03d_test.dart", dir, entry)
            print "import '"'package:flutter_test/flutter_test.dart'"';" >out
        }
        {
            printf "import '"'../../%s'"' as t%d;\n", $2, n >out
            calls = calls sprintf("  group('"'%s'"', ", $2)
            if (reset) calls = calls sprintf("() {\n    tearDownAll(resetAppState);\n    t%d.main();\n  });\n", n++)
            else calls = calls sprintf("t%d.main);\n", n++)
        }
        END { finish() }'
}

run_suite() {
    local suite="$1" total="$2" index="$3" count files
    shift 3

    count="$(shard_files "${suite}" "${total}" "${index}" | wc -l | tr -d ' ')"
    # `flutter test` on an empty directory fails.
    if ((count == 0)); then
        echo "${suite}: shard ${index} of ${total} has no test files"
        return
    fi

    entries="$(suite_dir "${suite}")/${ENTRY_DIR}"
    rm -rf "${entries}"
    trap 'rm -rf "${REPO_ROOT:?}/${entries}"' EXIT
    trap 'exit 130' INT TERM
    write_entries "${suite}" "${total}" "${index}" "${entries}"
    # `flutter test` starts files in this order.
    files="$(shard_entries "${suite}" "${total}" "${index}" | cut -f 1 | uniq)"

    cd "$(suite_dir "${suite}")"
    echo "${suite}: running ${count} test files in $(wc -l <<<"${files}" | tr -d ' ') entry file(s)"
    # shellcheck disable=SC2046,SC2086 # one word per number on purpose
    flutter test "$@" $(printf "${ENTRY_DIR}/entry_%03d_test.dart\n" ${files})
}

check_entries() {
    # Read back what the entry files import and run, not what the split says they should.
    local suite="$1" total="$2" covered index quote="'"
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/frontend-test-shard.XXXXXX")"
    trap 'rm -rf "${scratch}"' EXIT
    for ((index = 0; index < total; index++)); do
        write_entries "${suite}" "${total}" "${index}" "${scratch}/${index}"
    done
    for covered in "s|^import ${quote}\\.\\./\\.\\./(.*)${quote} as t[0-9]+;$|\\1|p" "s|^  group\\(${quote}(.*)${quote}, .*$|\\1|p"; do
        if ! diff <(list_files "${suite}") \
            <(find "${scratch}" -name 'entry_*' -exec sed -nE "${covered}" {} + | LC_ALL=C sort) >&2; then
            echo "error: the entry files of the ${total} ${suite} shards do not run the suite exactly once ('<' is missing, '>' runs twice)." >&2
            echo "  Fix the split in scripts/frontend-test-shard.bash." >&2
            exit 1
        fi
    done
    rm -rf "${scratch}"
}

check_suite() {
    local workflow="$1" suite="$2" target
    target="$(suite_target "${suite}")"

    local legs
    legs="$(grep -oE "suite: ${target} TOTAL_SHARDS=[0-9]+ SHARD_INDEX=[0-9]+" "${workflow}" || true)"
    if [[ -z "${legs}" ]]; then
        echo "error: no '${target} TOTAL_SHARDS=<n> SHARD_INDEX=<i>' leg in ${workflow}." >&2
        echo "  If its sharding was dropped on purpose, drop ${suite} from SPLIT_SUITES in scripts/frontend-test-shard.bash." >&2
        exit 1
    fi

    local totals total
    totals="$(sed -E 's/.*TOTAL_SHARDS=([0-9]+) .*/\1/' <<<"${legs}" | sort -u)"
    if [[ "$(wc -l <<<"${totals}")" -ne 1 ]]; then
        echo "error: the ${suite} legs in ${workflow} disagree on TOTAL_SHARDS: $(tr '\n' ' ' <<<"${totals}")" >&2
        echo "  Give every ${suite} leg the same TOTAL_SHARDS." >&2
        exit 1
    fi
    total="${totals}"

    local have want
    have="$(sed -E 's/.*SHARD_INDEX=//' <<<"${legs}" | sort -n)"
    want="$(seq 0 $((total - 1)))"
    if [[ "${have}" != "${want}" ]]; then
        echo "error: ${workflow} runs ${suite} SHARD_INDEX $(tr '\n' ' ' <<<"${have}")of TOTAL_SHARDS=${total}." >&2
        echo "  It needs one leg for each of 0..$((total - 1)), or part of the suite never runs." >&2
        exit 1
    fi

    check_entries "${suite}" "${total}"

    local index
    echo "${suite}: ${total} shards cover all $(list_files "${suite}" | wc -l) test files exactly once:"
    for index in ${have}; do
        echo "  shard ${index}: $(shard_files "${suite}" "${total}" "${index}" | wc -l) files"
    done
}

# A package runs in the shards check_suite checked or in a leg of its own. A dry
# run of each leg's make target names the packages that leg runs.
check_packages() {
    local workflow="$1"

    local legs targets
    legs="$(grep -oE 'suite: test/unit/frontend/packages.*' "${workflow}" || true)"
    targets="$(
        awk '/TOTAL_SHARDS=/ { print $2 }' <<<"${legs}" | sort -u
        awk '!/TOTAL_SHARDS=/ { print $2 }' <<<"${legs}"
    )"

    local target plan ran=""
    for target in ${targets}; do
        if ! plan="$("${MAKE:-make}" --no-print-directory -n "${target}")"; then
            echo "error: ${workflow} runs 'make ${target}', which make refuses (see above)." >&2
            exit 1
        fi
        ran+="$(sed -nE 's|^echo "Testing packages/([^ ".]+)\.\.\."$|\1|p' <<<"${plan}")"$'\n'
    done

    if ! diff <(find packages -mindepth 2 -maxdepth 2 -name test | cut -d / -f 2 | LC_ALL=C sort) \
        <(sed '/^$/d' <<<"${ran}" | LC_ALL=C sort) >&2; then
        echo "error: the legs in ${workflow} do not run every package exactly once ('<' is missing, '>' runs twice)." >&2
        echo "  A package runs in its own shards or in test/unit/frontend/packages/unsplit, never both." >&2
        exit 1
    fi
    echo "packages: the legs run every package exactly once"
}

check() {
    local workflow="$1" suite
    if [[ ! -f "${workflow}" ]]; then
        echo "error: ${workflow} not found. Pass the workflow that runs the shards as the second argument." >&2
        exit 1
    fi
    for suite in ${SPLIT_SUITES}; do
        check_suite "${workflow}" "${suite}"
    done
    check_entries quark_slides 1
    check_packages "${workflow}"
}

case "${1:-}" in
"" | -h | --help)
    usage
    ;;
check)
    check "${2:-.github/workflows/test.yml}"
    ;;
run)
    if [[ $# -lt 4 ]]; then
        usage >&2
        exit 1
    fi
    require_shard "$3" "$4"
    require_suite "$2"
    run_suite "$2" "$3" "$4" "${@:5}"
    ;;
jobs)
    jobs_for "${2:-auto}" "${@:3}"
    ;;
*)
    require_shard "$1" "${2:-}"
    require_suite "${3:-app}"
    shard_files "${3:-app}" "$1" "$2"
    ;;
esac

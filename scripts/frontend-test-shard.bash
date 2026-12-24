#! /usr/bin/env bash

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/frontend-test-shard.bash TOTAL_SHARDS SHARD_INDEX [PACKAGE]
       scripts/frontend-test-shard.bash check [WORKFLOW]

Splits a suite, the app's or one package's (every test/**/*_test.dart), by file.

  TOTAL_SHARDS SHARD_INDEX  Print the test files of one shard, one per line.
                            SHARD_INDEX is 0-based. The sorted file list is
                            dealt out round-robin, so shards differ by at most
                            one file and each file lands in exactly one.
  PACKAGE                   A directory under packages/ to split instead of the
                            app. Its paths are relative to that directory.
  check [WORKFLOW]          Read the TOTAL_SHARDS=<n> SHARD_INDEX=<i> legs of
                            each split suite out of WORKFLOW (default
                            .github/workflows/test.yml) and fail unless they
                            are indexes 0..n-1 of one n, once each, and their
                            files together are the whole suite with nothing
                            missing and nothing twice. Then fail unless the legs
                            run every package with a test/ directory once.

`flutter test --total-shards` splits the tests inside each file instead, so
every shard still compiles and loads every file (#3075). `make
test/unit/frontend/app TOTAL_SHARDS=<n> SHARD_INDEX=<i>` and `make
test/unit/frontend/packages/quark_widgets TOTAL_SHARDS=<n> SHARD_INDEX=<i>`
pass this script's slice to `flutter test` instead.
USAGE
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

# The suites the Makefile can split: "app" is the app, any other a package.
SPLIT_SUITES="app quark_widgets"

suite_dir() {
    if [[ "$1" == app ]]; then echo .; else echo "packages/$1"; fi
}

suite_target() {
    if [[ "$1" == app ]]; then echo test/unit/frontend/app; else echo "test/unit/frontend/packages/$1"; fi
}

list_files() {
    (cd "$(suite_dir "$1")" && find test -name '*_test.dart' | LC_ALL=C sort)
}

shard_files() {
    list_files "$1" | awk -v total="$2" -v index_="$3" '(NR - 1) % total == index_'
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

    local covered index
    covered="$(for index in ${have}; do shard_files "${suite}" "${total}" "${index}"; done | LC_ALL=C sort)"
    if ! diff <(list_files "${suite}") <(echo "${covered}") >&2; then
        echo "error: the ${total} ${suite} shards do not cover the suite exactly once ('<' is missing, '>' runs twice)." >&2
        echo "  Fix the split in scripts/frontend-test-shard.bash." >&2
        exit 1
    fi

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
    check_packages "${workflow}"
}

case "${1:-}" in
"" | -h | --help)
    usage
    ;;
check)
    check "${2:-.github/workflows/test.yml}"
    ;;
*)
    if [[ ! "$1" =~ ^[1-9][0-9]*$ || ! "${2:-}" =~ ^[0-9]+$ || "$2" -ge "$1" ]]; then
        echo "error: need TOTAL_SHARDS >= 1 and 0 <= SHARD_INDEX < TOTAL_SHARDS, got '$1' '${2:-}'." >&2
        echo "  Example: scripts/frontend-test-shard.bash 3 0" >&2
        exit 1
    fi
    suite="${3:-app}"
    if [[ ! -d "$(suite_dir "${suite}")/test" ]]; then
        echo "error: packages/${suite} has no test/ directory to split." >&2
        exit 1
    fi
    shard_files "${suite}" "$1" "$2"
    ;;
esac

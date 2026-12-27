#! /usr/bin/env bash

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/frontend-test-shard.bash TOTAL_SHARDS SHARD_INDEX [PACKAGE]
       scripts/frontend-test-shard.bash run SUITE TOTAL_SHARDS SHARD_INDEX PARTS [FLUTTER_ARG...]
       scripts/frontend-test-shard.bash jobs auto|N
       scripts/frontend-test-shard.bash check [WORKFLOW]

Splits a suite, the app's or one package's (every test/**/*_test.dart), by file.

  TOTAL_SHARDS SHARD_INDEX  Print the test files of one shard, one per line.
                            SHARD_INDEX is 0-based. The sorted file list is
                            dealt out round-robin, so shards differ by at most
                            one file and each file lands in exactly one.
  PACKAGE                   A directory under packages/ to split instead of the
                            app. Its paths are relative to that directory.
  run                       Run one shard of SUITE ("app" or a package), dealt
                            out again over PARTS `flutter test` processes side
                            by side. Each has a compiler of its own, and that
                            one-core process is what the tests wait for (#5653).
                            Part 1 prints as it runs, the others once they end.
                            Any failing part fails the run. PARTS may be "auto".
  jobs                      Print how many `flutter test` processes to run at
                            once: N, or for "auto" what this machine's CPUs and
                            memory fit, one per 2 CPUs and per 5 GB, at most 2.
  check [WORKFLOW]          Read the TOTAL_SHARDS=<n> SHARD_INDEX=<i> legs of
                            each split suite out of WORKFLOW (default
                            .github/workflows/test.yml) and fail unless they
                            are indexes 0..n-1 of one n, once each, and their
                            files together are the whole suite with nothing
                            missing and nothing twice, whole or run in 2 to 4
                            parts. Then fail unless the legs
                            run every package with a test/ directory once.

`flutter test --total-shards` splits the tests inside each file instead, so
every shard still compiles and loads every file (#3075). `make
test/unit/frontend/app TOTAL_SHARDS=<n> SHARD_INDEX=<i>` and `make
test/unit/frontend/packages/quark_widgets TOTAL_SHARDS=<n> SHARD_INDEX=<i>`
run this script's slice instead; FRONTEND_TEST_PARTS=<n> sets PARTS.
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

# Files of part $5 (0-based) of $4 in shard $3 of $2: dealing a shard out round-robin
# again is the same as one deal over TOTAL_SHARDS * PARTS.
part_files() {
    shard_files "$1" "$(($2 * $4))" "$(($3 + $2 * $5))"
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

# Runs `flutter test` in the background as part $1, whose files are $2, and returns once
# it has set itself up. Every process deletes and rewrites the same files under build/
# as it starts (the asset bundle, the native libraries), so two starting together, or one
# starting while another's tests run, break each other. The native assets manifest is the
# last of those files, so a part is paused once it is there, until all have started.
start_part() {
    local part="$1" files="$2" manifest=build/unit_test_assets/NativeAssetsManifest.json
    shift 2
    rm -f "${manifest}"
    # shellcheck disable=SC2086 # one path per line, none with a space
    if ((part == 0)); then
        flutter test "$@" ${files} &
    else
        flutter test "$@" ${files} >"${logs}/${part}" 2>&1 &
    fi
    pids[part]=$!
    while [[ ! -e "${manifest}" ]] && kill -0 "${pids[part]}" 2>/dev/null; do sleep 0.1; done
    kill -STOP "${pids[part]}" 2>/dev/null || true
}

stop_parts() {
    if ((${#pids[@]} > 0)); then
        kill "${pids[@]}" 2>/dev/null || true
        kill -CONT "${pids[@]}" 2>/dev/null || true
    fi
    rm -rf "${logs}"
}

run_suite() {
    local suite="$1" total="$2" index="$3" parts="$4"
    shift 4

    local files=() part
    for ((part = 0; part < parts; part++)); do
        files[part]="$(part_files "${suite}" "${total}" "${index}" "${parts}" "${part}")"
        # `flutter test` with no files would run the whole suite.
        if [[ -z "${files[part]}" ]]; then
            unset "files[part]"
            break
        fi
    done
    parts="${#files[@]}"
    if ((parts == 0)); then
        echo "${suite}: shard ${index} of ${total} has no test files"
        return
    fi

    cd "$(suite_dir "${suite}")"
    echo "${suite}: running $(printf '%s\n' "${files[@]}" | wc -l | tr -d ' ') test files in ${parts} part(s)"

    pids=()
    logs="$(mktemp -d "${TMPDIR:-/tmp}/frontend-test-shard.XXXXXX")"
    trap stop_parts EXIT
    trap 'exit 130' INT TERM

    local failed=""
    for ((part = 0; part < parts; part++)); do
        start_part "${part}" "${files[part]}" "$@"
    done
    kill -CONT "${pids[@]}" 2>/dev/null || true
    for ((part = 0; part < parts; part++)); do
        wait "${pids[part]}" || failed+=" $((part + 1))"
        if ((part > 0)); then
            echo "==> ${suite} part $((part + 1)) of ${parts}"
            cat "${logs}/${part}"
        fi
    done

    if [[ -n "${failed}" ]]; then
        echo "error: ${suite} part(s)${failed} of ${parts} failed; the failing tests are in the output above." >&2
        exit 1
    fi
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

    local covered index parts part
    for parts in 1 2 3 4; do
        covered="$(for index in ${have}; do
            for ((part = 0; part < parts; part++)); do
                part_files "${suite}" "${total}" "${index}" "${parts}" "${part}"
            done
        done | LC_ALL=C sort)"
        if ! diff <(list_files "${suite}") <(echo "${covered}") >&2; then
            echo "error: the ${total} ${suite} shards, each in ${parts} part(s), do not cover the suite exactly once ('<' is missing, '>' runs twice)." >&2
            echo "  Fix the split in scripts/frontend-test-shard.bash." >&2
            exit 1
        fi
    done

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
run)
    if [[ $# -lt 5 ]]; then
        usage >&2
        exit 1
    fi
    require_shard "$3" "$4"
    require_suite "$2"
    parts="$(jobs_for "$5")"
    run_suite "$2" "$3" "$4" "${parts}" "${@:6}"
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

#! /usr/bin/env bash

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/backend-race-shard.bash TOTAL_SHARDS SHARD_INDEX < packages
       scripts/backend-race-shard.bash check TOTAL_SHARDS < packages
       scripts/backend-race-shard.bash exec TEST_BINARY [ARG...]

Splits the backend race tests between CI jobs (#5547). The package list, one
import path per line, comes in on stdin.

  TOTAL_SHARDS SHARD_INDEX  Print the packages of one shard, slowest first.
                            SHARD_INDEX is 0-based. Each package goes to the
                            shard with the least time so far, by the seconds in
                            scripts/backend-race-weights.txt.
  check TOTAL_SHARDS        Fail unless the shards together hold every package:
                            a split package in all of them, any other in one.
  exec TEST_BINARY [ARG...] The `go test -exec` wrapper. A split package is in
                            every shard, and this runs only the shard's share
                            of its tests, dealt out round-robin. Any other
                            package runs whole. Reads TOTAL_SHARDS and
                            SHARD_INDEX from the environment.

`make test/unit/backend/race TOTAL_SHARDS=<n> SHARD_INDEX=<i>` runs one shard.
USAGE
}

WEIGHTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/backend-race-weights.txt"

# Packages too slow for one shard, as a regexp on the end of the import path and of
# the directory. go test runs a test binary in its package's directory.
SPLIT='/(internal/photos|internal/files|pkg/backup)$'

require_shard() {
    if [[ ! "$1" =~ ^[1-9][0-9]*$ || ! "$2" =~ ^(0|[1-9][0-9]*)$ || "$2" -ge "$1" ]]; then
        echo "error: need TOTAL_SHARDS >= 1 and 0 <= SHARD_INDEX < TOTAL_SHARDS, got '$1' '$2'." >&2
        echo "  Example: make test/unit/backend/race TOTAL_SHARDS=5 SHARD_INDEX=0" >&2
        exit 1
    fi
}

read_packages() {
    packages="$(sed '/^$/d' | LC_ALL=C sort)"
    if [[ -z "${packages}" ]]; then
        echo "error: no packages on stdin. Check that 'go list ./...' succeeds." >&2
        exit 1
    fi
}

shard_packages() {
    awk -v split_="${SPLIT}" '
        NR == FNR { if ($0 !~ /^#/) weight[$2] = $1; next }
        $0 ~ split_ { print 999999, $0; next }
        {
            path = $0
            sub(/^github\.com\/autobutler-org\/quark\//, "", path)
            print (path in weight ? weight[path] : 5), $0
        }
    ' "${WEIGHTS}" - <<<"${packages}" |
        LC_ALL=C sort -k1,1nr -k2 |
        awk -v total="$1" -v index_="$2" -v split_="${SPLIT}" '
            $2 ~ split_ { print $2; next }
            {
                least = 0
                for (i = 1; i < total; i++) if (load[i] + 0 < load[least] + 0) least = i
                load[least] += $1
                if (least == index_) print $2
            }
        '
}

check() {
    local total="$1" index want got
    want="$(awk -v total="${total}" -v split_="${SPLIT}" '
        { for (i = 0; i < ($0 ~ split_ ? total : 1); i++) print }' <<<"${packages}")"
    got="$(for ((index = 0; index < total; index++)); do shard_packages "${total}" "${index}"; done | LC_ALL=C sort)"
    if ! diff <(echo "${want}") <(echo "${got}") >&2; then
        echo "error: the ${total} race shards do not cover the packages ('<' is missing, '>' is extra)." >&2
        echo "  Fix the split in scripts/backend-race-shard.bash." >&2
        exit 1
    fi
    echo "race: ${total} shards cover all $(wc -l <<<"${packages}" | tr -d ' ') packages"
}

exec_binary() {
    local binary="$1" tests
    if [[ ! "${PWD}" =~ ${SPLIT} ]]; then
        exec "$@"
    fi
    tests="$("${binary}" -test.list=.)"
    tests="$(awk -v total="${TOTAL_SHARDS}" -v index_="${SHARD_INDEX}" '
        (NR - 1) % total == index_' <<<"${tests}" | paste -s -d '|' -)"
    exec "$@" "-test.run=^(${tests})\$"
}

case "${1:-}" in
"" | -h | --help)
    usage
    ;;
check)
    require_shard "${2:-}" 0
    read_packages
    check "$2"
    ;;
exec)
    if [[ $# -lt 2 ]]; then
        usage >&2
        exit 1
    fi
    require_shard "${TOTAL_SHARDS:-}" "${SHARD_INDEX:-}"
    shift
    exec_binary "$@"
    ;;
*)
    require_shard "$1" "${2:-}"
    read_packages
    shard_packages "$1" "$2"
    ;;
esac

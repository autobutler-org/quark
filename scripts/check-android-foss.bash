#! /usr/bin/env bash

# Fails if the Flutter or Android build introduces Firebase, Google Play Services,
# or Google Services dependencies (#1602).
#
# Keeping pubspec.yaml, pubspec.lock, and android/ free of proprietary Google
# Services preserves degoogled Android and F-Droid eligibility.
#
# Usage: scripts/check-android-foss.bash [repo-root]
# cspell:words degoogled lockfiles

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/check-android-foss.bash [ROOT_DIR]

Verifies that pubspec.yaml, pubspec.lock, and android/ contain zero Firebase,
com.google.gms, play-services, or google-services dependencies.

Options:
  -h, --help    Show this help.
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${1:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

FORBIDDEN_REGEX='firebase|com\.google\.gms|com\.google\.android\.gms|play[-_]services|google[-_]services'

failed=0

fail() {
    echo "check-android-foss: $*" >&2
    failed=1
}

scan_file() {
    local file="$1" comment_re="$2" rel_path
    rel_path="${file#"${ROOT_DIR}/"}"
    local hits
    hits="$(awk -v c="${comment_re}" -v pat="${FORBIDDEN_REGEX}" '
        c != "" && $0 ~ c { next }
        tolower($0) ~ pat { printf "%d:%s\n", NR, $0 }
    ' "${file}")"
    if [[ -n "${hits}" ]]; then
        while IFS= read -r line; do
            fail "forbidden Google Services / Firebase dependency in ${rel_path}:${line}"
        done <<< "${hits}"
    fi
}

if [[ ! -f "${ROOT_DIR}/pubspec.yaml" ]]; then
    fail "missing ${ROOT_DIR}/pubspec.yaml"
else
    scan_file "${ROOT_DIR}/pubspec.yaml" '^[[:space:]]*#'
fi

if [[ ! -f "${ROOT_DIR}/pubspec.lock" ]]; then
    fail "missing ${ROOT_DIR}/pubspec.lock"
else
    scan_file "${ROOT_DIR}/pubspec.lock" '^[[:space:]]*#'
fi

if [[ ! -d "${ROOT_DIR}/android" ]]; then
    fail "missing ${ROOT_DIR}/android directory"
else
    while IFS= read -r gs_file; do
        [[ -n "${gs_file}" ]] || continue
        fail "forbidden Google Services config file: ${gs_file#"${ROOT_DIR}/"}"
    done < <(find "${ROOT_DIR}/android" \
        \( -name '.gradle' -o -name 'build' -o -name '.cxx' \) -prune -o \
        -type f -name 'google-services.json' -print | sort)

    while IFS= read -r file; do
        [[ -n "${file}" ]] || continue
        # Skip binary files (icons, jks, jars, etc.).
        if ! grep -Iq . "${file}" 2>/dev/null; then
            continue
        fi
        case "${file}" in
            *.kts|*.gradle|*.kt|*.java)
                scan_file "${file}" '^[[:space:]]*//'
                ;;
            *.properties|*.yaml|*.yml|*.lockfile)
                scan_file "${file}" '^[[:space:]]*#'
                ;;
            *)
                scan_file "${file}" ''
                ;;
        esac
    done < <(find "${ROOT_DIR}/android" \
        \( -name '.gradle' -o -name 'build' -o -name '.cxx' \) -prune -o \
        -type f -print | sort)
fi

if [[ "${failed}" -ne 0 ]]; then
    echo >&2
    echo "Quark must remain free of Firebase and Google Play Services so degoogled" >&2
    echo "Android and F-Droid distribution stay possible (see #1602)." >&2
    exit 1
fi

echo "OK: Android and Flutter dependencies contain no Firebase or Google Services."

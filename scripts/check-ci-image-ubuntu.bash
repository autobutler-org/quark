#! /usr/bin/env bash
# cspell:words bionic impish oracular RLENGTH sourceline toupper

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/check-ci-image-ubuntu.bash [ROOT_DIR]

Verifies that ci/backend.Dockerfile, ci/frontend.Dockerfile, and
ci/full.Dockerfile build FROM the same Ubuntu release that
linux/AppImageBuilder.yml bundles apt libraries from (#5549).

Options:
  -h, --help    Show this help.
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

if [[ $# -gt 1 ]]; then
    echo "check-ci-image-ubuntu: too many arguments" >&2
    usage >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${1:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

RECIPE_REL="linux/AppImageBuilder.yml"
RECIPE_PATH="${ROOT_DIR}/${RECIPE_REL}"
IMAGE_FILES=(
    "ci/backend.Dockerfile"
    "ci/frontend.Dockerfile"
    "ci/full.Dockerfile"
)

suite_to_release() {
    case "$1" in
        bionic)   echo "18.04" ;;
        focal)    echo "20.04" ;;
        impish)   echo "21.10" ;;
        jammy)    echo "22.04" ;;
        kinetic)  echo "22.10" ;;
        lunar)    echo "23.04" ;;
        mantic)   echo "23.10" ;;
        noble)    echo "24.04" ;;
        oracular) echo "24.10" ;;
        plucky)   echo "25.04" ;;
        questing) echo "25.10" ;;
        resolute) echo "26.04" ;;
        *)        return 1 ;;
    esac
}

if [[ ! -f "${RECIPE_PATH}" ]]; then
    echo "check-ci-image-ubuntu: missing ${RECIPE_REL} under ${ROOT_DIR}" >&2
    exit 1
fi

source_lines="$(awk '
    /^[[:space:]]*(#|$)/ { next }
    {
        match($0, /^[[:space:]]*/)
        indent = RLENGTH
        trimmed = substr($0, indent + 1)

        if (indent == 0) {
            in_appdir = (trimmed ~ /^AppDir:[[:space:]]*(#.*)?$/)
            in_apt = 0
            in_sources = 0
            next
        }

        if (!in_appdir) {
            next
        }

        if (in_sources) {
            if (indent < sources_indent || (indent == sources_indent && trimmed !~ /^-[[:space:]]/)) {
                in_sources = 0
            }
        }

        if (in_apt && !in_sources) {
            if (indent <= apt_indent) {
                in_apt = 0
            }
        }

        if (!in_apt) {
            if (trimmed ~ /^apt:[[:space:]]*(#.*)?$/) {
                in_apt = 1
                apt_indent = indent
            }
            next
        }

        if (!in_sources) {
            if (trimmed ~ /^sources:[[:space:]]*(#.*)?$/) {
                in_sources = 1
                sources_indent = indent
            }
            next
        }

        if (trimmed ~ /^(-[[:space:]]+)?sourceline:[[:space:]]*/) {
            val = trimmed
            sub(/^(-[[:space:]]+)?sourceline:[[:space:]]*/, "", val)
            print val
        }
    }
' "${RECIPE_PATH}")"

if [[ -z "${source_lines}" ]]; then
    echo "check-ci-image-ubuntu: no sourceline entries found under AppDir.apt.sources in ${RECIPE_REL}" >&2
    exit 1
fi

expected_suite=""
while IFS= read -r raw_line; do
    [[ -n "${raw_line}" ]] || continue
    val="${raw_line#"${raw_line%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"

    if [[ "${val}" == \'*\'* ]]; then
        val="${val#\'}"
        val="${val%%\'*}"
    elif [[ "${val}" == \"*\"* ]]; then
        val="${val#\"}"
        val="${val%%\"*}"
    else
        val="${val%%[[:space:]]#*}"
        val="${val%"${val##*[![:space:]]}"}"
    fi

    if ! [[ "${val}" =~ ^deb(-src)?[[:space:]]+(.*)$ ]]; then
        echo "check-ci-image-ubuntu: malformed apt sourceline '${val}' in ${RECIPE_REL}" >&2
        exit 1
    fi
    rest="${BASH_REMATCH[2]}"
    if [[ "${rest}" =~ ^\[[^]]*\][[:space:]]+(.*)$ ]]; then
        rest="${BASH_REMATCH[1]}"
    fi

    uri=""
    suite=""
    read -r uri suite _ <<< "${rest}"
    if [[ -z "${uri}" || -z "${suite}" || ! "${suite}" =~ ^[a-z]+(-[a-z]+)*$ ]]; then
        echo "check-ci-image-ubuntu: could not parse Ubuntu suite from sourceline '${val}' in ${RECIPE_REL}" >&2
        exit 1
    fi

    suite_base="${suite%%-*}"
    if [[ -z "${expected_suite}" ]]; then
        expected_suite="${suite_base}"
    elif [[ "${suite_base}" != "${expected_suite}" ]]; then
        echo "check-ci-image-ubuntu: inconsistent Ubuntu suites in ${RECIPE_REL}: '${expected_suite}' and '${suite_base}'" >&2
        exit 1
    fi
done <<< "${source_lines}"

if ! expected_release="$(suite_to_release "${expected_suite}")"; then
    echo "check-ci-image-ubuntu: unknown Ubuntu suite '${expected_suite}' in ${RECIPE_REL}" >&2
    exit 1
fi

failed=0
fail() {
    echo "check-ci-image-ubuntu: $*" >&2
    failed=1
}

for dockerfile in "${IMAGE_FILES[@]}"; do
    dockerfile_path="${ROOT_DIR}/${dockerfile}"
    if [[ ! -f "${dockerfile_path}" ]]; then
        fail "missing ${dockerfile} under ${ROOT_DIR}"
        continue
    fi

    from_entries="$(awk '
        /^[[:space:]]*#/ { next }
        toupper($1) == "FROM" {
            for (i = 2; i <= NF; i++) {
                if ($i !~ /^--/) {
                    print NR ":" $i
                    break
                }
            }
        }
    ' "${dockerfile_path}")"

    if [[ -z "${from_entries}" ]]; then
        fail "${dockerfile} has no FROM instruction, expected ubuntu:${expected_release} (suite ${expected_suite} in ${RECIPE_REL})"
        continue
    fi

    while IFS=: read -r line_no image_rest; do
        [[ -n "${line_no}" ]] || continue
        image_no_digest="${image_rest%%@*}"
        if [[ "${image_no_digest}" =~ ^ubuntu:(.+)$ ]]; then
            actual_release="${BASH_REMATCH[1]}"
            if [[ "${actual_release}" != "${expected_release}" ]]; then
                fail "${dockerfile}:${line_no} uses ${image_rest} (release ${actual_release}), expected ubuntu:${expected_release} (release ${expected_release}, suite ${expected_suite} in ${RECIPE_REL})"
            fi
        else
            fail "${dockerfile}:${line_no} uses ${image_rest}, expected ubuntu:${expected_release} (release ${expected_release}, suite ${expected_suite} in ${RECIPE_REL})"
        fi
    done <<< "${from_entries}"
done

if [[ "${failed}" -ne 0 ]]; then
    exit 1
fi

echo "OK: CI images use ubuntu:${expected_release}, matching ${expected_suite} in ${RECIPE_REL}."

#! /usr/bin/env bash

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/ci-image-base.bash [--runs-json FILE]

Prints the head SHA of the most recent prior successful publishing run of
ci-image.yml (push or workflow_dispatch on main) so push runs compare against
the last commit whose images were actually published (#4407).

Environment variables:
  GITHUB_RUN_NUMBER  Current workflow run number (integer, required)
  GITHUB_SHA         Current commit SHA (required)
  GITHUB_REPOSITORY  owner/repo slug (required unless --runs-json is given)
  WORKFLOW_FILE      Workflow file name (default: ci-image.yml)
  BRANCH             Target branch (default: main)

Exits 0 with empty stdout on API or parse errors so callers fail open and
build every image rather than skipping a needed build.
USAGE
    exit 0
fi

RUNS_JSON=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --runs-json)
            if [[ $# -lt 2 || -z "${2}" ]]; then
                echo "error: --runs-json requires a file path" >&2
                exit 2
            fi
            RUNS_JSON="$2"
            shift 2
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

WORKFLOW_FILE="${WORKFLOW_FILE:-ci-image.yml}"
BRANCH="${BRANCH:-main}"

if ! [[ "${GITHUB_RUN_NUMBER:-}" =~ ^[0-9]+$ ]]; then
    echo "ci-image-base: GITHUB_RUN_NUMBER must be an integer; failing open" >&2
    exit 0
fi
if [[ -z "${GITHUB_SHA:-}" ]]; then
    echo "ci-image-base: GITHUB_SHA is required; failing open" >&2
    exit 0
fi

if [[ -n "${RUNS_JSON}" ]]; then
    if ! payload="$(cat -- "${RUNS_JSON}" 2>/dev/null)"; then
        echo "ci-image-base: failed to read ${RUNS_JSON}; failing open" >&2
        exit 0
    fi
else
    if [[ -z "${GITHUB_REPOSITORY:-}" ]]; then
        echo "ci-image-base: GITHUB_REPOSITORY is required; failing open" >&2
        exit 0
    fi
    endpoint="repos/${GITHUB_REPOSITORY}/actions/workflows/${WORKFLOW_FILE}/runs?branch=${BRANCH}&status=success&per_page=100"
    if ! payload="$(gh api "${endpoint}" 2>/dev/null)"; then
        echo "ci-image-base: failed to query ${endpoint}; failing open" >&2
        exit 0
    fi
fi

# Ignore PR/merge-group runs (even from fork branches named main), failed or
# canceled runs (already excluded by status=success when live, guarded here for
# offline fixtures), runs at or above our run_number (safe on re-runs), and our
# own SHA.
if ! sha="$(printf '%s' "${payload}" | jq -r \
    --argjson run_number "${GITHUB_RUN_NUMBER}" \
    --arg head_sha "${GITHUB_SHA}" '
    (.workflow_runs // [])
    | map(select(
        (.event == "push" or .event == "workflow_dispatch")
        and .conclusion == "success"
        and ((.run_number // 0) < $run_number)
        and (.head_sha != $head_sha)
        and ((.head_sha // "") | test("^[0-9a-f]{40}$"))
      ))
    | if length == 0 then "" else (max_by(.run_number).head_sha) end
' 2>/dev/null)"; then
    echo "ci-image-base: failed to parse workflow runs JSON; failing open" >&2
    exit 0
fi

if [[ -n "${sha}" ]]; then
    printf '%s\n' "${sha}"
fi

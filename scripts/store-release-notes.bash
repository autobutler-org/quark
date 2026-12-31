#! /usr/bin/env bash

# Prints a GitHub release's notes as the plain text the app stores take: Google Play
# allows 500 characters and TestFlight 4000, and neither renders Markdown.

set -euo pipefail

REPO="autobutler-org/quark"

usage() {
    cat <<'USAGE'
Usage: scripts/store-release-notes.bash --tag vX.Y.Z --max-chars N [--body-file PATH]

Prints the part of a GitHub release's notes above "What's Changed" as plain text. A
release without one gets its feat, fix and perf pull request titles. Notes over the limit
end with a link to the release. A release with neither prints nothing.

Options:
  --tag vX.Y.Z       The release to read.
  --max-chars N      The store's limit, at least 100. Google Play: 500. TestFlight: 4000.
  --body-file PATH   Read the release's Markdown from a file instead of GitHub.
  -h, --help         Show this help.

Reading from GitHub needs gh, signed in with 'gh auth login' or GH_TOKEN.
USAGE
}

die() {
    echo "Error: $1" >&2
    shift
    for line in "$@"; do echo "  ${line}" >&2; done
    exit 1
}

TAG=""
MAX_CHARS=""
BODY_FILE=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --tag) TAG="${2:?--tag needs a value}"; shift 2 ;;
        --max-chars) MAX_CHARS="${2:?--max-chars needs a number}"; shift 2 ;;
        --body-file) BODY_FILE="${2:?--body-file needs a path}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'" >&2; echo >&2; usage >&2; exit 2 ;;
    esac
done
[[ -n "${TAG}" && -n "${MAX_CHARS}" ]] || { usage >&2; exit 2; }
[[ "${TAG}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "'${TAG}' is not a release tag." "It looks like v0.78.3."
# Below 100 the link to the rest leaves no room for any notes.
[[ "${MAX_CHARS}" =~ ^[0-9]+$ && "${MAX_CHARS}" -ge 100 ]] || die "--max-chars must be a number of at least 100."

if [[ -n "${BODY_FILE}" ]]; then
    BODY="$(<"${BODY_FILE}")"
else
    command -v gh >/dev/null 2>&1 || die "'gh' is required but not installed." "See https://cli.github.com"
    BODY="$(gh release view "${TAG}" --repo "${REPO}" --json body --jq .body)"
fi

jq -rn --arg body "${BODY}" --argjson max "${MAX_CHARS}" \
    --arg more "More: https://github.com/${REPO}/releases/tag/${TAG}" '
    def trim_blank: sub("^\\s+"; "") | sub("\\s+$"; "");
    def plain:
        gsub("\\[(?<text>[^\\]]*)\\]\\([^)]*\\)"; .text)
        | gsub("\\*\\*|`"; "")
        | gsub("(?<start>^|\n)#+ +"; .start)
        | gsub("\n{3,}"; "\n\n")
        | trim_blank;
    # A line that is only a heading: "## Title" or "**Title**".
    def heading: test("^(#+ .*|\\*\\*[^*]+\\*\\*:?)\\s*$");

    ($body | gsub("\r"; "")) as $body
    | ($body | [splits("(^|\n)(## +(What.s Changed|Changelog)|\\*\\*Full Changelog\\*\\*)")][0]) as $written
    | (if ($written | plain) != "" then $written else
        [$body | split("\n")[]
            | capture("^\\* +([0-9a-f]{40}:? +)?(feat|fix|perf)(\\([^)]*\\))?!?: +(?<title>.*)$").title
            | sub(" by @\\S+ in https?://\\S+$"; "") | sub(" \\(#[0-9]+\\)$"; "")
            | "- " + .] | join("\n")
      end) as $source
    | ($source | plain) as $text
    | if $text == "" then empty
      elif ($text | length) <= $max then $text
      else
        ($max - ($more | length) - 2) as $room
        | ($source | trim_blank | split("\n")) as $lines
        # The most whole lines that fit, never ending on a heading with nothing under it.
        | [range(1; $lines | length)
            | select($lines[. - 1] | (heading or test("^\\s*$")) | not)
            | $lines[:.] | join("\n") | plain
            | select(length <= $room)]
        | (last // ($text[:$room - 1] | sub("\\s+\\S*$"; "") + "…")) + "\n\n" + $more
      end'

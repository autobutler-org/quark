#! /usr/bin/env bash

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/check-log-upload.bash

Checks that Quark binaries do not link the networking library's diagnostic
log uploader (#3786, #4605):

  1. cmd/quark does not depend on tailscale.com at all (the server talks to
     the system tailscaled over its Unix-socket LocalAPI).
  2. Every Go build in packages/tailnet_flutter/hook/build.dart go through
     the argument list that passes the ts_omit_logtail build tag.
  3. With that tag, packages/tailnet_flutter/cmd/tsnetbridge links the omit
     variant of tailscale.com/logtail and the disabled log-upload feature flag.
  4. A tsnetbridge binary built with that tag does not link
     logtail.(*Logger).sendLocked, which is the real uploader. The omit variant
     has no such method.

The vendor log host name is not a useful signal. A normal link already drops
it, so its absence does not mean the tag was applied. sendLocked is present
without the tag and absent with it.

Not part of `make check`: it builds a Go binary. CI runs it from the
check-backend job.
USAGE
    exit 0
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

if ! command -v go >/dev/null 2>&1; then
    echo "error: go is not installed. Install Go, then run this again."
    exit 1
fi

fail() {
    echo "error: $*"
    exit 1
}

server_ts_deps="$(go list -deps ./cmd/quark | grep -E '^tailscale\.com(/|$)' || true)"
if [[ -n "$server_ts_deps" ]]; then
    fail "./cmd/quark must not depend on tailscale.com (found: ${server_ts_deps})."
fi

hook_build="packages/tailnet_flutter/hook/build.dart"
if ! grep -q "'ts_omit_logtail'" "$hook_build"; then
    fail "${hook_build} must pass ts_omit_logtail so every library compiles out diagnostic log upload (#3786)."
fi

# The definition plus two call sites: c-shared (Android, Linux, macOS, Windows) and c-archive (iOS).
go_build_args=$(grep -c '_goBuildArgs(' "$hook_build" || true)
if [[ "$go_build_args" -ne 3 ]]; then
    fail "${hook_build}: every Go build must call _goBuildArgs, which passes ts_omit_logtail (found ${go_build_args} mentions, want 3)."
fi

# go list prints one line per dependency. Keep the one line for this package.
go_files() {
    local pkg="$1"
    local import_path="$2"
    go list -tags ts_omit_logtail -deps -f "{{if eq .ImportPath \"${import_path}\"}}{{join .GoFiles \" \"}}{{end}}" "$pkg" \
        | grep -v '^$' \
        || true
}

has_file() {
    local files="$1"
    local want="$2"
    local f
    for f in $files; do
        if [[ "$f" == "$want" ]]; then
            return 0
        fi
    done
    return 1
}

check_omit() {
    local pkg="$1"
    logtail_files="$(go_files "$pkg" tailscale.com/logtail)"
    if ! has_file "$logtail_files" logtail_omit.go; then
        fail "${pkg}: ts_omit_logtail did not select logtail_omit.go (got: ${logtail_files:-none})."
    fi
    if has_file "$logtail_files" logtail.go; then
        fail "${pkg}: logtail.go is still compiled with ts_omit_logtail."
    fi

    feature_files="$(go_files "$pkg" tailscale.com/feature/buildfeatures)" # cspell:disable-line
    if ! has_file "$feature_files" feature_logtail_disabled.go; then
        fail "${pkg}: ts_omit_logtail did not select feature_logtail_disabled.go (got: ${feature_files:-none})."
    fi
    if has_file "$feature_files" feature_logtail_enabled.go; then
        fail "${pkg}: feature_logtail_enabled.go is still compiled with ts_omit_logtail."
    fi
}

(
    cd packages/tailnet_flutter
    check_omit ./cmd/tsnetbridge
)

outdir="$(mktemp -d)"
trap 'rm -rf "$outdir"' EXIT

# The phone libraries are c-shared and c-archive, which need CGO, but the
# uploader is plain Go: the tag decides which files are linked, not the build
# mode.
echo "building packages/tailnet_flutter/cmd/tsnetbridge with ts_omit_logtail"
(
    cd packages/tailnet_flutter
    CGO_ENABLED=0 go build -tags ts_omit_logtail -o "$outdir/tsnetbridge" ./cmd/tsnetbridge
)

nm_out="$(go tool nm "$outdir/tsnetbridge")" || fail "go tool nm failed on tsnetbridge."
if grep -F -q 'tailscale.com/logtail.(*Logger).sendLocked' <<<"$nm_out"; then
    fail "tsnetbridge: the diagnostic log uploader is linked (logtail.(*Logger).sendLocked). ts_omit_logtail did not compile it out."
fi

echo "cmd/quark does not depend on tailscale.com and diagnostic log upload is compiled out of tsnetbridge"

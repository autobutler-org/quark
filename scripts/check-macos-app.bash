#! /usr/bin/env bash
# cspell:words archs gopclntab lipo otool tsnetbridge

set -euo pipefail

if [[ $# -ne 1 || "$1" == "-h" || "$1" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/check-macos-app.bash APP

Checks that a built macOS app bundles the Go tsnetbridge library (exports
tailnet_start and includes __gopclntab) for every architecture the app runs on,
and not a stub, so remote access cannot go missing silently (#5676).
make build/frontend/macos runs it on the app it built.

Exits 0 when clean, 1 with one line per violation otherwise.
USAGE
    [[ $# -eq 1 ]] && exit 0
    exit 1
fi

app="$1"
main="$app/Contents/MacOS/quark"
lib="$app/Contents/Frameworks/tsnetbridge.framework/tsnetbridge"
for file in "$main" "$lib"; do
    if [[ ! -f "$file" ]]; then
        echo "macOS app check: $file is missing. Build the app with 'make build/frontend/macos'." >&2
        exit 1
    fi
done

failures=0
archs="$(lipo -archs "$main")"
for arch in $archs; do
    if ! symbols="$(nm -gU -arch "$arch" "$lib")"; then
        echo "macOS app check: $lib has no $arch build" >&2
        failures=1
        continue
    fi
    if ! grep -q ' _tailnet_start$' <<<"$symbols"; then
        echo "macOS app check: $lib ($arch) does not export tailnet_start" >&2
        failures=1
    fi
    load_commands="$(otool -arch "$arch" -l "$lib")"
    if ! grep -q '__gopclntab' <<<"$load_commands"; then
        echo "macOS app check: $lib ($arch) is a stub, not the Go tsnetbridge library" >&2
        failures=1
    fi
done
[[ $failures -eq 0 ]] || exit 1
echo "macOS app check: the Go tsnetbridge library is bundled for $archs"

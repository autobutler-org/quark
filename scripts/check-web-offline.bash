#!/usr/bin/env bash
# Fails when a web build would reach Google at runtime (#4216).
#
# The Quark has to work with no internet, and a cold start must not tell Google
# who is using it. Flutter's engine still carries its two CDN defaults as
# strings: the CanvasKit URL in flutter.js and the font base URL in
# main.dart.js. Both are inert only while the build overrides them, so this
# checks the overrides are in place, that nothing else names a Google host, and
# that every font in web/fonts/ is still one the engine asks for: a Flutter
# upgrade that rolls the fonts to new paths would leave ours never asked for
# and the app drawing boxes offline.
#
# Usage: scripts/check-web-offline.bash [build dir], default internal/server/public.
# cspell:ignore gstatic rhoa
set -euo pipefail

dir="${1:-internal/server/public}"
failed=0
fail() {
	echo "check-web-offline: $*" >&2
	failed=1
}

if [[ ! -f "$dir/main.dart.js" || ! -f "$dir/flutter_bootstrap.js" ]]; then
	echo "check-web-offline: no web build in $dir; run make build/frontend/web" >&2
	exit 1
fi

# The only Google URLs allowed are the engine defaults the checks below prove
# are overridden.
allowed='^(https://www\.gstatic\.com/flutter-canvaskit|https://fonts\.gstatic\.com/s/)$'
while IFS= read -r url; do
	[[ "$url" =~ $allowed ]] || fail "$url is referenced by the build"
done < <(grep -rhoaE "https?://[A-Za-z0-9.-]*(gstatic|googleapis)\.com[^\"' )\\]*" "$dir" | sort -u)

grep -q '"useLocalCanvasKit":true' "$dir/flutter_bootstrap.js" ||
	fail "CanvasKit loads from www.gstatic.com: build with --no-web-resources-cdn"
grep -qE 'fontFallbackBaseUrl:[[:space:]]*(assetBase[[:space:]]*\+[[:space:]]*)?"fonts/"' "$dir/flutter_bootstrap.js" ||
	fail "fonts load from fonts.gstatic.com: web/flutter_bootstrap.js must set fontFallbackBaseUrl"
[[ -f "$dir/canvaskit/canvaskit.wasm" ]] || fail "canvaskit/canvaskit.wasm is missing from the build"

# Roboto is the engine's default font, loaded on every start. The engine reads
# it from the font base URL unless the manifest declares it, and the build
# declares it (with its own copy) when CanvasKit is bundled.
grep -q '"family":"Roboto"' "$dir/assets/FontManifest.json" ||
	fail "assets/FontManifest.json declares no Roboto, so the engine fetches it on every start"

while IFS= read -r font; do
	grep -qF "$font" "$dir/main.dart.js" ||
		fail "the engine no longer asks for fonts/$font; Flutter rolled its fonts, refresh web/fonts/"
done < <(cd "$dir/fonts" && find . -name '*.woff2' | sed 's#^\./##' | sort)

exit "$failed"

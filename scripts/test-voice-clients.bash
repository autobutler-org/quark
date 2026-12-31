#! /usr/bin/env bash
# Puts real voice room clients in one room of a real Quark (#5980): the app's
# own voice code, on the WebRTC library the apps use and in a browser. Each one
# works out for itself whether it hears the others.
#
# Nothing shows on the screen, plays a sound or uses the microphone or the camera. The Quark
# is one `go test` starts on a database of its own.
# cspell:words voicetest LSUI fobjc dynamiclib DYLD autoplay
set -euo pipefail

apps=0
browsers=2
idle=5
build=1
folder="$PWD/build/voice"
app="$folder/VoiceTest.app"

usage() {
    cat <<'USAGE'
Usage: scripts/test-voice-clients.bash [--apps <n>] [--browsers <n>] [--idle <seconds>] [--no-build]

  --apps <n>        how many macOS apps join (default 0; needs a Mac with Xcode)
  --browsers <n>    how many Chrome pages join (default 2)
  --idle <seconds>  how long the room is left alone, to see that nobody drops
                    out (default 5)
  --no-build        run what the last run built

There have to be two clients or more. Needs PostgreSQL (make serve/postgres)
and livekit-server (make setup/test-tools).
USAGE
}

fail() {
    echo "test-voice-clients: $1" >&2
    exit 1
}

while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --apps) apps="${2:-}" && shift 2 ;;
        --browsers) browsers="${2:-}" && shift 2 ;;
        --idle) idle="${2:-}" && shift 2 ;;
        --no-build) build=0 && shift ;;
        -h | --help) usage && exit 0 ;;
        *) usage >&2 && fail "unknown option: $1" ;;
    esac
done
[[ "$apps" =~ ^[0-9]+$ && "$browsers" =~ ^[0-9]+$ && "$idle" =~ ^[0-9]+$ ]] || fail "--apps, --browsers and --idle take a number"
((apps + browsers >= 2)) || fail "nobody to talk to: ask for two clients or more"
command -v livekit-server >/dev/null || fail "livekit-server is not installed: run \`make setup/test-tools\`"
if ((apps > 0)); then
    [[ "$(uname -s)" == Darwin ]] || fail "--apps needs a Mac: leave it out to test browsers only"
fi
if ((browsers > 0)); then
    chrome="${CHROME_EXECUTABLE:-}"
    for candidate in "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" google-chrome chromium; do
        [[ -n "$chrome" ]] || chrome="$(command -v "$candidate" || true)"
    done
    [[ -n "$chrome" ]] || fail "Chrome is not installed: install it, or set CHROME_EXECUTABLE to its path"
fi

# A copy of the app with an id of its own, so that it can't touch the data or
# the microphone permission of a Quark installed here.
make_app() {
    local built=build/macos/Build/Products/Debug
    local hooks="$app/Contents/Frameworks/voice_room_hooks.dylib"
    flutter build macos --debug --target=integration_test/voice_rooms_test.dart
    mkdir -p "$folder"
    rm -rf "$app"
    ditto "$built/quark.app" "$app"
    rm -rf "$app/Contents/PlugIns"
    plutil -replace CFBundleIdentifier -string org.autobutler.quark.voicetest "$app/Contents/Info.plist"
    # No Dock icon, and it never comes to the front.
    plutil -replace LSUIElement -bool YES "$app/Contents/Info.plist"
    clang -fobjc-arc -dynamiclib -F "$built" -framework WebRTC -framework Foundation -framework AVFoundation \
        -framework CoreMedia \
        -o "$hooks" test/support/voice_room_hooks.m
    codesign --force --sign - "$hooks"
    codesign --force --sign - --entitlements macos/Runner/DebugProfile.entitlements "$app"
}

if ((build)); then
    if ((browsers > 0)); then
        flutter build web --wasm --no-web-resources-cdn --target=integration_test/voice_rooms_test.dart --output="$folder/web"
    fi
    if ((apps > 0)); then make_app; fi
fi

clients=()
for ((i = 0; i < apps; i++)); do
    # --background is the app's own switch for starting without a window.
    clients+=("DYLD_INSERT_LIBRARIES='$app/Contents/Frameworks/voice_room_hooks.dylib' exec '$app/Contents/MacOS/quark' --background")
done
for ((i = 0; i < browsers; i++)); do
    # The second of its made-up cameras is one WebRTC can't send on Linux.
    # What Chrome leaves running would hold the test's output open.
    clients+=("exec '$chrome' --headless=new --mute-audio --no-first-run --use-fake-device-for-media-stream=device-count=3 --use-fake-ui-for-media-stream --autoplay-policy=no-user-gesture-required --user-data-dir=\"\$VOICE_CLIENT_PROFILE\" http://127.0.0.1:41985/ >/dev/null 2>&1")
done

QUARK_VOICE_CLIENTS="$(printf '%s\n' "${clients[@]}")" \
    QUARK_VOICE_CLIENTS_WEB="$folder/web" \
    QUARK_VOICE_CLIENTS_IDLE="$idle" \
    go test -count=1 -timeout "$((idle + 600))s" -run '^TestClients$' -v ./internal/voice

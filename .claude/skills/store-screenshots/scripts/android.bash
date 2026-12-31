#!/usr/bin/env bash
# Takes the Google Play phone screenshots from demo mode on a running Android emulator.
# See ../SKILL.md. bash 3.2 compatible, so it runs with the bash macOS ships.
set -euo pipefail

readonly PKG=org.autobutler.quark
readonly ACTIVITY=$PKG/org.autobutler.MainActivity
readonly DEFAULT_APK=build/app/outputs/flutter-apk/app-release.apk

usage() {
  cat <<USAGE
usage: android.bash <out-dir> [apk]
       android.bash restore

Installs the APK (default: $DEFAULT_APK), starts demo mode, and writes the
1080x1920 PNGs to <out-dir>. 'restore' puts the emulator's screen back,
which a normal run also does when it ends.

It uninstalls any Quark already on the emulator, so it refuses a real phone.
USAGE
}

die() { echo "Error: $1" >&2; exit 1; }

restore() {
  adb shell am broadcast -a com.android.systemui.demo -e command exit >/dev/null || true
  adb shell settings delete global sysui_demo_allowed >/dev/null || true
  adb shell wm size reset || true
}

bar() { adb shell am broadcast -a com.android.systemui.demo -e command "$@" >/dev/null; }

# The center of the first node whose text or description starts with $1, as "x y".
find_label() {
  # Flutter only builds its labels once asked, so the first dump has none.
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || return 0
  adb exec-out cat /sdcard/ui.xml | python3 -I -c '
import re, sys, xml.etree.ElementTree as ET
for n in ET.fromstring(sys.stdin.read()).iter("node"):
    if any((n.get(a) or "").startswith(sys.argv[1]) for a in ("text", "content-desc")):
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", n.get("bounds")))
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
' "$1"
}

wait_for() {
  local at
  for _ in $(seq 20); do
    at="$(find_label "$1")"
    if [ -n "$at" ]; then echo "$at"; return; fi
    sleep 1
  done
  die "'$1' never appeared. Look at the emulator; its wording may have changed."
}

# shellcheck disable=SC2086 # "x y" is two arguments on purpose.
tap() { local at; at="$(wait_for "$1")"; adb shell input tap $at; }

# Taps $1 until $2 appears, scrolling down while $1 is out of view. A tap on an app that is still
# starting is lost, and the sign-in page moves its demo button down when a notice loads above it.
tap_until() {
  local at
  for _ in $(seq 20); do
    [ -z "$(find_label "$2")" ] || return 0
    at="$(find_label "$1")"
    # shellcheck disable=SC2086 # "x y" is two arguments on purpose.
    if [ -n "$at" ]; then adb shell input tap $at; else adb shell input swipe 540 1500 540 300; fi
    sleep 2
  done
  die "tapping '$1' never led to '$2'. Look at the emulator; its wording may have changed."
}

# Opens an app from the drawer. The brand button has no label of its own, but it
# is in the same place on every page. A quark:// link does not move a running app.
open_app() {
  for _ in $(seq 20); do
    [ -z "$(find_label "Settings")" ] || { tap "$1"; return; }
    adb shell input tap 68 179
    sleep 2
  done
  die "the drawer never opened. Its button may have moved."
}

# Saves the screen as $1 once $2 is on it.
shot() {
  wait_for "$2" >/dev/null
  sleep 3 # Page transitions and thumbnails.
  # Google Play refuses the alpha channel screencap writes.
  adb exec-out screencap -p | ffmpeg -loglevel error -y -f png_pipe -i - -pix_fmt rgb24 "$out/$1.png"
  echo "$out/$1.png"
}

case "${1:-}" in
  "" | -h | --help) usage; [ -n "${1:-}" ] || exit 2; exit 0 ;;
esac

command -v adb >/dev/null || die "adb is not on PATH. Add the Android SDK's platform-tools directory."
command -v ffmpeg >/dev/null || die "ffmpeg is not installed. Run 'brew install ffmpeg' first."
[ "$(adb get-state 2>/dev/null)" = device ] || die "need exactly one running emulator. Run 'make emulate/android' first."
[ "$(adb shell getprop ro.kernel.qemu | tr -d '\r')" = 1 ] || die "the connected device is not an emulator."

if [ "$1" = restore ]; then restore; exit 0; fi

out="$1"
apk="${2:-$DEFAULT_APK}"
[ -f "$apk" ] || die "no APK at $apk. Run 'make build/frontend/android FLUTTER_BUILD_MODE=release' first."
mkdir -p "$out"
trap restore EXIT

# Play takes 9:16 or squarer, and today's phones are taller.
adb shell wm size 1080x1920
adb shell settings put global sysui_demo_allowed 1
bar enter
bar clock -e hhmm 0900
bar battery -e level 100 -e plugged false
bar network -e wifi show -e level 4 -e fully true -e mobile hide
bar notifications -e visible false

adb uninstall "$PKG" >/dev/null 2>&1 || true
adb install "$apk"
adb shell am start -n "$ACTIVITY" >/dev/null
tap_until "I Agree" "Welcome back"
tap_until "Try demo" "Account"

# The order here is the order in the store listing.
open_app "Photos"
tap "Sort"
tap "Name (A-Z)" # Every sample is from its own day, so by date the grid is mostly empty.
shot 01-photos "aurora.jpg"
tap "lighthouse.jpg"
shot 02-photo "Info"
adb shell input keyevent BACK
open_app "Files"
wait_for "Notes" >/dev/null
tap "Photos"
shot 03-files "aurora.jpg"
open_app "Calendar"
shot 04-calendar "Previous week"
open_app "Music"
shot 05-music "First Light"

#! /usr/bin/env bash
# cspell:words screencap logcat pidof

# Install a ProbeAgent-enabled Android debug APK, launch the app, wait for
# ProbeAgent to become ready, and run the requested .probe files (#2065).
#
# Captures a JUnit report into the report directory on every run, plus a
# screenshot and logcat dump on failure so CI runs have diagnostics without
# needing to reproduce locally.

set -euo pipefail

APP_ID="org.autobutler.quark"
MAIN_ACTIVITY="org.autobutler.MainActivity"

usage() {
    cat <<'USAGE'
Usage: scripts/run-probe-android.bash --apk <path> [--report-dir <dir>] [--clear-data] [--ready-timeout <secs>] <probe-file>...

Installs the APK onto the connected Android device/emulator, waits for
ProbeAgent to emit its session token, and runs `probe test` against the given
.probe files.
USAGE
}

apk=""
report_dir="test-results/probe"
clear_data=0
ready_timeout=120
probe_files=()

while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --apk)
            apk="${2:-}"
            shift 2
            ;;
        --report-dir)
            report_dir="${2:-}"
            shift 2
            ;;
        --clear-data)
            clear_data=1
            shift
            ;;
        --ready-timeout)
            ready_timeout="${2:-}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            probe_files+=("$@")
            break
            ;;
        -*)
            echo "run-probe-android: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            probe_files+=("$1")
            shift
            ;;
    esac
done

if [[ -z "${apk}" || "${#probe_files[@]}" -eq 0 ]]; then
    usage >&2
    exit 2
fi

if ! command -v probe >/dev/null 2>&1; then
    echo "run-probe-android: probe CLI missing; run 'make setup/probe'" >&2
    exit 1
fi

if ! command -v adb >/dev/null 2>&1; then
    echo "run-probe-android: adb missing from PATH" >&2
    exit 1
fi

if [[ ! -f "${apk}" ]]; then
    echo "run-probe-android: APK not found at ${apk}" >&2
    exit 1
fi

if ! adb get-state >/dev/null 2>&1; then
    echo "run-probe-android: no Android device/emulator connected (adb). Start one with: make emulate/android" >&2
    exit 1
fi

rm -rf "${report_dir}"
mkdir -p "${report_dir}"

capture_diagnostics() {
    echo "==> Capturing Android failure diagnostics into ${report_dir}" >&2
    if ! adb exec-out screencap -p > "${report_dir}/failure-screen.png" 2>/dev/null; then
        rm -f "${report_dir}/failure-screen.png"
    fi
    adb logcat -d > "${report_dir}/logcat.txt" 2>/dev/null || true
    if [[ -s "${report_dir}/logcat.txt" ]]; then
        echo "--- Relevant logcat tail ---" >&2
        grep -E 'flutter|ProbeAgent|PROBE_|AndroidRuntime|FATAL' "${report_dir}/logcat.txt" | tail -n 60 >&2 || true
    fi
}

echo "==> Installing ${apk}"
adb install -r "${apk}"

if [[ "${clear_data}" -eq 1 ]]; then
    echo "==> Clearing app data for ${APP_ID}"
    adb shell pm clear "${APP_ID}" >/dev/null
fi

adb logcat -c || true

echo "==> Launching ${APP_ID}/${MAIN_ACTIVITY}"
adb shell am start -W -n "${APP_ID}/${MAIN_ACTIVITY}"

echo "==> Waiting up to ${ready_timeout}s for ProbeAgent readiness"
ready=0
for elapsed in $(seq 1 "${ready_timeout}"); do
    token="$(adb shell run-as "${APP_ID}" cat cache/probe/token 2>/dev/null | tr -d '\r\n' || true)"
    if [[ -n "${token}" ]]; then
        echo "==> ProbeAgent ready after ${elapsed}s (token file present)"
        ready=1
        break
    fi
    if adb logcat -d 2>/dev/null | grep -q 'PROBE_TOKEN='; then
        echo "==> ProbeAgent ready after ${elapsed}s (PROBE_TOKEN observed in logcat)"
        ready=1
        break
    fi
    sleep 1
done

if [[ "${ready}" -ne 1 ]]; then
    echo "run-probe-android: ProbeAgent did not become ready within ${ready_timeout}s" >&2
    capture_diagnostics
    exit 1
fi

echo "==> Running probe test: ${probe_files[*]}"
set +e
probe test \
    -v \
    -y \
    --disable-animations \
    --format junit \
    -o "${report_dir}/junit.xml" \
    "${probe_files[@]}"
probe_status=$?
set -e

if [[ -d "test-results/probe/reports" && "${report_dir}" != "test-results/probe" ]]; then
    cp -R "test-results/probe/reports" "${report_dir}/reports" || true
fi

if [[ "${probe_status}" -ne 0 ]]; then
    capture_diagnostics
fi

exit "${probe_status}"

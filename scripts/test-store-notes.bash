#! /usr/bin/env bash

# Tests scripts/store-release-notes.bash, and the App Store Connect scripts
# (ios-testflight-notes.bash, ios-next-build-number.bash) against a local mock API that
# checks each token's signature. Nothing touches the network.
# cspell:words ecparam genkey lstrip nocrypt noout pubout removeprefix returncode rfile
# cspell:words rpartition rtrimstr topk urllib urlparse urlsafe wfile

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NOTES="${REPO_ROOT}/scripts/store-release-notes.bash"
TESTFLIGHT="${REPO_ROOT}/scripts/ios-testflight-notes.bash"
NEXT_BUILD="${REPO_ROOT}/scripts/ios-next-build-number.bash"

for cmd in openssl curl jq python3; do
    command -v "${cmd}" >/dev/null 2>&1 || {
        echo "test-store-notes: '${cmd}' is required but not installed." >&2
        exit 1
    }
done

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-store-notes.XXXXXX")"
SERVER_PID=""
cleanup() {
    if [[ -n "${SERVER_PID}" ]]; then
        kill "${SERVER_PID}" 2>/dev/null || true
        wait "${SERVER_PID}" 2>/dev/null || true
    fi
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

failures=0
pass() { echo "ok $1"; }
fail() {
    echo "FAIL $1: $2" >&2
    failures=$((failures + 1))
}
equal() {
    if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "wanted '$2', got '$3'"; fi
}

# notes MAX BODY prints what store-release-notes.bash makes of a release body.
notes() {
    printf '%b' "$2" > "${WORK_DIR}/body.md"
    "${NOTES}" --tag v1.2.3 --max-chars "$1" --body-file "${WORK_DIR}/body.md"
}
MORE="More: https://github.com/autobutler-org/quark/releases/tag/v1.2.3"
CHANGES="## What's Changed\n* feat: talk in rooms by @a in https://github.com/o/r/pull/1\n"

equal "keeps the hand-written part as plain text" \
    $'Voice rooms\n- Turn on Hide names in Settings, see the guide.\n\nNext' \
    "$(notes 500 "**Voice rooms**\r\n- Turn on **Hide names** in \`Settings\`, see [the guide](https://example.com/a).\r\n\r\n\r\n### Next\r\n\r\n${CHANGES}")"
equal "falls back to the features and fixes" \
    $'- talk in rooms\n- keep the bar on screen\n- load faster' \
    "$(notes 500 "${CHANGES}* docs: explain rooms by @a in https://github.com/o/r/pull/2\n* fix(chat): keep the bar on screen by @b in https://github.com/o/r/pull/3\n* perf!: load faster by @b in https://github.com/o/r/pull/4\n\n**Full Changelog**: https://github.com/o/r/compare/a...b")"
equal "reads the changelog GoReleaser writes" $'- share a file' \
    "$(notes 500 "## Changelog\n* 01bedacacd4d404c6ceba3768ae26c5eca2bbb7c chore: tidy (#1)\n* a79ed3878958a195f85eb8ecae591fed4a38c8ca feat: share a file (#5902)\n\n---\nReleased by [GoReleaser](https://github.com/goreleaser/goreleaser).")"
equal "prints nothing when there is nothing to say" "" \
    "$(notes 500 "## What's Changed\n* docs: explain rooms by @a in https://github.com/o/r/pull/2\n")"
equal "prints nothing for an empty body" "" "$(notes 500 "")"

equal "keeps whole lines and links to the rest when it is too long" \
    $'Rooms\n- One short line that fits\n\n'"${MORE}" \
    "$(notes 130 "**Rooms**\n- One short line that fits\n\n**Alerts**\n- Another line that is much too long to fit in what is left of the space there is for all of these notes\n")"
long="$(notes 120 "This single paragraph is far longer than the space there is for it, so it has to stop somewhere in the middle of a sentence\n")"
equal "cuts at a word when the first line is too long" \
    $'This single paragraph is far longer than the space…\n\n'"${MORE}" "${long}"
exact="$(printf 'é%.0s' $(seq 500))"
equal "counts characters, not bytes" "${exact}" "$(notes 500 "${exact}")"
for max in 100 137 250 499; do
    length="$(notes "${max}" "**A**\n- one two three\n- four five six seven eight nine ten eleven twelve\n\n**B**\n$(printf -- '- word é word word\\n%.0s' $(seq 40))" | jq -Rrs 'rtrimstr("\n") | length')"
    if [[ "${length}" -le "${max}" ]]; then pass "stays within ${max} characters"; else fail "stays within ${max} characters" "got ${length}"; fi
done
if "${NOTES}" --tag 1.2.3 --max-chars 500 --body-file /dev/null >/dev/null 2>&1; then
    fail "refuses a tag that is not a version" "it succeeded"
else
    pass "refuses a tag that is not a version"
fi

# Mock App Store Connect. The app has iOS builds 1 and 2 of 1.2.3; build 2 shows up on the
# third request, after an outage. Build 3 already has its notes, and 9 never arrives.
openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null \
    | openssl pkcs8 -topk8 -nocrypt -out "${WORK_DIR}/key.p8"
openssl ec -in "${WORK_DIR}/key.p8" -pubout -out "${WORK_DIR}/key.pub" 2>/dev/null

python3 - "${WORK_DIR}" <<'PY' &
import base64
import http.server
import json
import os
import subprocess
import sys
import urllib.parse

work_dir = sys.argv[1]
state = {"polls": 0}


def unb64(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def der_int(raw):
    raw = raw.lstrip(b"\0") or b"\0"
    raw = b"\0" + raw if raw[0] & 0x80 else raw
    return b"\x02" + bytes([len(raw)]) + raw


# JWS carries r||s; openssl verifies the DER form of the same pair.
def token_ok(header):
    signed, _, signature = header.removeprefix("Bearer ").rpartition(".")
    claims = json.loads(unb64(signed.split(".")[1]))
    raw = unb64(signature)
    pair = der_int(raw[:32]) + der_int(raw[32:])
    sig_path = os.path.join(work_dir, "sig.der")
    with open(sig_path, "wb") as f:
        f.write(b"\x30" + bytes([len(pair)]) + pair)
    verified = subprocess.run(
        ["openssl", "dgst", "-sha256", "-verify", os.path.join(work_dir, "key.pub"), "-signature", sig_path],
        input=signed.encode(), capture_output=True, check=False,
    ).returncode == 0
    return verified and len(raw) == 64 and claims["iss"] == "issuer-1" and claims["aud"] == "appstoreconnect-v1"


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _handle(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode()
        if not token_ok(self.headers.get("Authorization", "")):
            self._send(401, {"errors": [{"title": "Unauthorized", "detail": "bad token"}]})
            return
        url = urllib.parse.urlparse(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        if self.command != "GET":
            with open(os.path.join(work_dir, "requests.log"), "a", encoding="utf-8") as f:
                f.write(f"{self.command} {url.path} {body}\n")
            self._send(201, {"data": {}})
        elif url.path == "/v1/apps" and query.get("filter[bundleId]") == "org.autobutler.quark":
            self._send(200, {"data": [{"id": "app-1"}]})
        elif url.path == "/v1/builds" and query.get("filter[app]") == "app-1" \
                and query.get("filter[preReleaseVersion.version]") == "1.2.3":
            number = query.get("filter[version]")
            if number is None:
                self._send(200, {"data": [{"id": f"b{n}", "attributes": {"version": str(n)}} for n in (1, 2)]})
            elif query.get("filter[preReleaseVersion.platform]") != "IOS":
                self._send(400, {"errors": [{"title": "Bad", "detail": "no platform: a Mac build could match"}]})
            elif number == "2":
                state["polls"] += 1
                if state["polls"] == 1:
                    self._send(503, {})
                else:
                    self._send(200, {"data": [{"id": "b2"}] if state["polls"] > 2 else []})
            else:
                self._send(200, {"data": [{"id": "b3"}] if number == "3" else []})
        elif url.path == "/v1/builds/b2/betaBuildLocalizations":
            self._send(200, {"data": [{"id": "loc-fr", "attributes": {"locale": "fr-FR"}}]})
        elif url.path == "/v1/builds/b3/betaBuildLocalizations":
            self._send(200, {"data": [{"id": "loc-en", "attributes": {"locale": "en-US"}}]})
        else:
            self._send(404, {"errors": [{"title": "Not found", "detail": self.path}]})

    do_GET = do_POST = do_PATCH = _handle


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(os.path.join(work_dir, "port"), "w", encoding="utf-8") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
PY
SERVER_PID=$!
for _ in $(seq 1 50); do
    [[ -s "${WORK_DIR}/port" ]] && break
    sleep 0.1
done
[[ -s "${WORK_DIR}/port" ]] || { echo "Mock server did not start." >&2; exit 1; }

APP_STORE_CONNECT_API_BASE="http://127.0.0.1:$(<"${WORK_DIR}/port")/v1"
export APP_STORE_CONNECT_API_BASE
export APP_STORE_CONNECT_KEY_ID="KEY1" APP_STORE_CONNECT_ISSUER_ID="issuer-1"
APP_STORE_CONNECT_PRIVATE_KEY="$(<"${WORK_DIR}/key.p8")"
export APP_STORE_CONNECT_PRIVATE_KEY

# An ECDSA signature's r or s starts with a zero byte about once in 128, and openssl
# then prints it short. A token built from a wrongly padded one is refused with a 401.
pad32() { (source "${REPO_ROOT}/scripts/ios-asc-auth.bash"; asc_pad32 "$1"); }
HEX62="$(printf 'ab%.0s' $(seq 31))"
equal "pads a signature number that starts with a zero byte" "00${HEX62}" "$(pad32 "${HEX62}")"
equal "keeps a full-length signature number" "cd${HEX62}" "$(pad32 "cd${HEX62}")"
equal "drops the sign byte from a signature number" "cd${HEX62}" "$(pad32 "00cd${HEX62}")"

# testflight WANT_EXIT WANT_TEXT WANT_REQUESTS LABEL ARGS...
testflight() {
    local want_exit="$1" want_text="$2" want_requests="$3" label="$4" out code=0 requests
    shift 4
    : > "${WORK_DIR}/requests.log"
    out="$("${TESTFLIGHT}" --version 1.2.3 --poll-interval 0.1 "$@" 2>&1)" || code=$?
    requests="$(<"${WORK_DIR}/requests.log")"
    if [[ "${code}" -eq "${want_exit}" && "${out}" == *"${want_text}"* && "${requests}" == "${want_requests}" ]]; then
        pass "${label}"
    else
        fail "${label}" "wanted exit ${want_exit}, '${want_text}' and '${want_requests}'; got exit ${code}, '${out}' and '${requests}'"
    fi
}
printf -- '- Rooms\n- "Quotes"\n' > "${WORK_DIR}/notes.txt"
NOTES_ATTR='"whatsNew":"- Rooms\n- \"Quotes\""'

equal "ios-next-build-number reads the highest build" \
    $'Highest existing build for org.autobutler.quark 1.2.3 is 2; next is 3.\n3' \
    "$("${NEXT_BUILD}" --version 1.2.3 2>&1)"

testflight 0 "Added the notes" \
    'POST /v1/betaBuildLocalizations {"data":{"type":"betaBuildLocalizations","attributes":{"locale":"en-US",'"${NOTES_ATTR}"'},"relationships":{"build":{"data":{"type":"builds","id":"b2"}}}}}' \
    "waits out an outage and processing, then adds the notes" \
    --build-number 2 --notes-file "${WORK_DIR}/notes.txt" --poll-seconds 20
testflight 0 "Added the notes" \
    'PATCH /v1/betaBuildLocalizations/loc-en {"data":{"type":"betaBuildLocalizations","id":"loc-en","attributes":{'"${NOTES_ATTR}"'}}}' \
    "replaces the notes a build already has" \
    --build-number 3 --notes-file "${WORK_DIR}/notes.txt" --poll-seconds 20
testflight 1 "did not appear" "" "gives up on a build that never appears" \
    --build-number 9 --notes-file "${WORK_DIR}/notes.txt" --poll-seconds 1
testflight 0 "No notes" "" "does nothing without notes" \
    --build-number 2 --notes-file /dev/null
printf 'é%.0s' $(seq 4001) > "${WORK_DIR}/long.txt"
testflight 1 "4001 characters" "" "refuses notes over 4000 characters" \
    --build-number 2 --notes-file "${WORK_DIR}/long.txt"
start="$(date +%s)"
APP_STORE_CONNECT_ISSUER_ID="someone-else" testflight 1 "rejected the credentials (401)" "" \
    "fails at once on rejected credentials" \
    --build-number 2 --notes-file "${WORK_DIR}/notes.txt" --poll-seconds 30
[[ $(($(date +%s) - start)) -lt 10 ]] || fail "fails at once on rejected credentials" "it kept polling"

if [[ "${failures}" -ne 0 ]]; then
    echo "test-store-notes: ${failures} failed" >&2
    exit 1
fi
echo "test-store-notes: all passed"

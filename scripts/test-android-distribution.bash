#! /usr/bin/env bash

# Automated tests for Android direct-distribution scripts (#1602):
#   - scripts/android-play-auth.bash (via android-download-play-apk.bash)
#   - scripts/android-download-play-apk.bash (polling, download, cert check, checksum)
#   - scripts/check-android-foss.bash (real repo + synthetic positive/negative fixtures)
#
# Uses a local Python mock Play Developer API + OAuth2 token server and real
# keytool/jarsigner-signed ZIP fixtures, so nothing touches the network.
# cspell:words bundletool digestalg genrsa gson jarsigner Lcom libpairipcore licensecheck noprompt pairip rawfile removeprefix rfile sigalg testpass urllib urlparse urlsafe wfile writestr

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DOWNLOAD_SCRIPT="${REPO_ROOT}/scripts/android-download-play-apk.bash"
PUBLISH_SCRIPT="${REPO_ROOT}/scripts/android-publish.bash"
FOSS_SCRIPT="${REPO_ROOT}/scripts/check-android-foss.bash"

for cmd in openssl curl jq python3 keytool jarsigner; do
    command -v "${cmd}" >/dev/null 2>&1 || {
        echo "test-android-distribution: '${cmd}' is required but not installed." >&2
        exit 1
    }
done

# The fixtures are signed ZIPs without a real AndroidManifest.xml, which the SDK's
# apksigner refuses. Hide the SDK so keytool checks them; test 3 covers apksigner.
unset ANDROID_HOME ANDROID_SDK_ROOT

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-android-dist.XXXXXX")"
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
pass() {
    echo "ok $1"
}
fail() {
    echo "FAIL $1: $2" >&2
    failures=$((failures + 1))
}

# 1. Generate synthetic service account RSA key + JSON.
openssl genrsa -out "${WORK_DIR}/sa.pem" 2048 >/dev/null 2>&1
SA_JSON="$(jq -cn \
    --arg email "release-test@quark-test.iam.gserviceaccount.com" \
    --rawfile key "${WORK_DIR}/sa.pem" \
    '{type:"service_account", client_email:$email, private_key:$key}')"

# 2. Generate two real keystores and sign sample APKs with jarsigner.
keytool -genkeypair -noprompt \
    -keystore "${WORK_DIR}/good.jks" \
    -storepass testpass -keypass testpass \
    -alias good -keyalg RSA -keysize 2048 -validity 365 \
    -dname "CN=Quark Play Deployment Test, O=Autobutler, C=US" >/dev/null 2>&1

keytool -genkeypair -noprompt \
    -keystore "${WORK_DIR}/wrong.jks" \
    -storepass testpass -keypass testpass \
    -alias wrong -keyalg RSA -keysize 2048 -validity 365 \
    -dname "CN=Quark Upload Key Test, O=Autobutler, C=US" >/dev/null 2>&1

GOOD_FP="$(keytool -list -v -keystore "${WORK_DIR}/good.jks" -storepass testpass -alias good 2>/dev/null \
    | sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9A-Fa-f:]+).*/\1/p' | head -1)"
[[ -n "${GOOD_FP}" ]] || { echo "Failed to read good.jks SHA-256 fingerprint" >&2; exit 1; }

python3 - "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/pairip-manifest.apk" "${WORK_DIR}/pairip-dex.apk" <<'PY'
import sys, zipfile

unsigned_apk, pairip_manifest_apk, pairip_dex_apk = sys.argv[1:4]

def utf16_entry(text: str) -> bytes:
    return len(text).to_bytes(2, "little") + text.encode("utf-16-le") + b"\x00\x00"

# Every bundletool-derived APK carries com.android.vending.splits in its binary
# UTF-16LE string pool; clean APKs must pass with it present.
clean_manifest = (
    b"\x03\x00\x08\x00"
    + utf16_entry("org.autobutler.quark")
    + utf16_entry("com.android.vending.splits")
)

with zipfile.ZipFile(unsigned_apk, "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("AndroidManifest.xml", clean_manifest)
    zf.writestr("classes.dex", b"dummy-dex")

# Emulates the binary UTF-16LE AndroidManifest.xml Google Play's automatic
# protection writes when wrapping an AAB (#6019).
pairip_manifest = (
    clean_manifest
    + utf16_entry("com.pairip.application.Application")
    + b"\xff"
    + utf16_entry("com.pairip.licensecheck.LicenseActivity")
    + utf16_entry("com.android.vending.CHECK_LICENSE")
)

with zipfile.ZipFile(pairip_manifest_apk, "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("AndroidManifest.xml", pairip_manifest)
    zf.writestr("classes.dex", b"dummy-dex")

with zipfile.ZipFile(pairip_dex_apk, "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("AndroidManifest.xml", clean_manifest)
    zf.writestr("classes.dex", b"dummy-dex")
    zf.writestr("classes2.dex", b"dex\n035\x00Lcom/pairip/licensecheck/LicenseClient;\x00")
    zf.writestr("lib/arm64-v8a/libpairipcore.so", b"\x7fELF-dummy")
PY

cp "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/good.apk"
cp "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/wrong.apk"

jarsigner -keystore "${WORK_DIR}/good.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/good.apk" good >/dev/null 2>&1
jarsigner -keystore "${WORK_DIR}/good.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/pairip-manifest.apk" good >/dev/null 2>&1
jarsigner -keystore "${WORK_DIR}/good.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/pairip-dex.apk" good >/dev/null 2>&1
jarsigner -keystore "${WORK_DIR}/wrong.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/wrong.apk" wrong >/dev/null 2>&1

# 3. Start local mock OAuth2 + Play Developer API v3 HTTP server.
PORT_FILE="${WORK_DIR}/server.port"
python3 - "${PORT_FILE}" "${WORK_DIR}/good.apk" "${WORK_DIR}/wrong.apk" "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/pairip-manifest.apk" "${WORK_DIR}/pairip-dex.apk" "${GOOD_FP}" "${WORK_DIR}" <<'PY' &
import base64
import http.server
import json
import os
import sys
import urllib.parse

port_file, good_apk, wrong_apk, unsigned_apk, pairip_manifest_apk, pairip_dex_apk, good_fp, work_dir = sys.argv[1:9]
EDIT = "/androidpublisher/v3/applications/org.autobutler.quark/edits/edit-1"

state = {"poll_attempts_3600": 0}

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    # Every call that changes an edit, for the publish tests to read back.
    def _record(self, body=b""):
        with open(os.path.join(work_dir, "requests.log"), "a", encoding="utf-8") as f:
            f.write(f"{self.command} {self.path} {body.decode('utf-8', 'replace')}\n")

    def _send_json(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_file(self, path):
        with open(path, "rb") as f:
            data = f.read()
        self.send_response(200)
        self.send_header("Content-Type", "application/vnd.android.package-archive")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        if self.path == "/token":
            length = int(self.headers.get("Content-Length", "0"))
            body = self.rfile.read(length).decode("utf-8")
            params = urllib.parse.parse_qs(body)
            if params.get("grant_type") != ["urn:ietf:params:oauth:grant-type:jwt-bearer"]:
                self._send_json(400, {"error": "unsupported_grant_type"})
                return
            assertion = params.get("assertion", [""])[0]
            parts = assertion.split(".")
            if len(parts) != 3 or not all(parts):
                self._send_json(400, {"error": "invalid_grant", "error_description": "malformed JWT"})
                return
            padded = parts[1] + "=" * ((4 - len(parts[1]) % 4) % 4)
            claims = json.loads(base64.urlsafe_b64decode(padded))
            if claims.get("iss") != "release-test@quark-test.iam.gserviceaccount.com":
                self._send_json(401, {"error": "invalid_client"})
                return
            if claims.get("scope") != "https://www.googleapis.com/auth/androidpublisher":
                self._send_json(400, {"error": "invalid_scope"})
                return
            self._send_json(200, {"access_token": "mock-play-token", "token_type": "Bearer"})
            return

        if self.headers.get("Authorization") != "Bearer mock-play-token":
            self._send_json(401, {"error": {"message": "missing or invalid token"}})
            return

        length = int(self.headers.get("Content-Length", "0"))
        if length > 0:
            self.rfile.read(length)

        parsed = urllib.parse.urlparse(self.path)
        if parsed.path == "/androidpublisher/v3/applications/org.autobutler.quark/edits":
            self._send_json(200, {"id": "edit-1"})
            return
        if parsed.path == "/upload/androidpublisher/v3/applications/org.autobutler.quark/edits/edit-1/bundles":
            self._record()
            self._send_json(200, {"versionCode": 3600})
            return
        if parsed.path == f"{EDIT}:commit":
            self._record()
            # The error Google documents for edits.commit while a release is in review.
            if "ERROR_IF_IN_REVIEW" in parsed.query and os.path.exists(os.path.join(work_dir, "in-review")):
                self._send_json(400, {"error": {
                    "code": 400,
                    "message": "You already have changes in review.",
                    "status": "FAILED_PRECONDITION",
                    "details": [{"reason": "CHANGES_ALREADY_IN_REVIEW"}],
                }})
                return
            self._send_json(200, {"id": "edit-1"})
            return

        self._send_json(404, {"error": {"message": f"unexpected POST path: {self.path}"}})

    def do_PUT(self):
        if self.headers.get("Authorization") != "Bearer mock-play-token":
            self._send_json(401, {"error": {"message": "missing or invalid token"}})
            return
        self._record(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        track = self.path.removeprefix(f"{EDIT}/tracks/")
        if track in ("internal", "alpha", "beta"):
            self._send_json(200, {"track": track})
            return
        self._send_json(404, {"error": {"message": f"unexpected PUT path: {self.path}"}})

    def do_DELETE(self):
        if self.headers.get("Authorization") != "Bearer mock-play-token":
            self._send_json(401, {"error": {"message": "missing or invalid token"}})
            return
        if self.path == EDIT:
            self._record()
            self.send_response(204)
            self.end_headers()
            return
        self._send_json(404, {"error": {"message": f"unexpected DELETE path: {self.path}"}})

    def do_GET(self):
        if self.headers.get("Authorization") != "Bearer mock-play-token":
            self._send_json(401, {"error": {"message": "missing or invalid token"}})
            return

        parsed = urllib.parse.urlparse(self.path)
        p = parsed.path

        if p == "/androidpublisher/v3/applications/org.autobutler.quark/generatedApks/3600":
            state["poll_attempts_3600"] += 1
            attempt = state["poll_attempts_3600"]
            if attempt == 1:
                self._send_json(404, {"error": {"message": "bundle still processing"}})
            elif attempt == 2:
                self._send_json(200, {"generatedApks": [{"generatedSplitApks": []}]})
            else:
                self._send_json(200, {
                    "generatedApks": [{
                        "certificateSha256Fingerprint": good_fp,
                        "generatedUniversalApk": {"downloadId": "dl-good-1"},
                    }]
                })
            return

        if p == "/androidpublisher/v3/applications/org.autobutler.quark/generatedApks/3601":
            self._send_json(200, {
                "generatedApks": [{
                    "generatedUniversalApk": {"downloadId": "dl-wrong-1"},
                }]
            })
            return

        if p == "/androidpublisher/v3/applications/org.autobutler.quark/generatedApks/3602":
            self._send_json(200, {
                "generatedApks": [{
                    "generatedUniversalApk": {"downloadId": "dl-unsigned-1"},
                }]
            })
            return

        if p == "/androidpublisher/v3/applications/org.autobutler.quark/generatedApks/3603":
            self._send_json(200, {"generatedApks": [{"generatedSplitApks": []}]})
            return

        if p == "/androidpublisher/v3/applications/org.autobutler.quark/generatedApks/3604":
            self._send_json(403, {"error": {"message": "Permission denied"}})
            return

        if p == "/androidpublisher/v3/applications/org.autobutler.quark/generatedApks/3605":
            self._send_json(200, {
                "generatedApks": [{
                    "certificateSha256Fingerprint": good_fp,
                    "generatedUniversalApk": {"downloadId": "dl-pairip-manifest-1"},
                }]
            })
            return

        if p == "/androidpublisher/v3/applications/org.autobutler.quark/generatedApks/3606":
            self._send_json(200, {
                "generatedApks": [{
                    "certificateSha256Fingerprint": good_fp,
                    "generatedUniversalApk": {"downloadId": "dl-pairip-dex-1"},
                }]
            })
            return

        if p.endswith("/downloads/dl-good-1:download") and parsed.query == "alt=media":
            self._send_file(good_apk)
            return
        if p.endswith("/downloads/dl-wrong-1:download") and parsed.query == "alt=media":
            self._send_file(wrong_apk)
            return
        if p.endswith("/downloads/dl-unsigned-1:download") and parsed.query == "alt=media":
            self._send_file(unsigned_apk)
            return
        if p.endswith("/downloads/dl-pairip-manifest-1:download") and parsed.query == "alt=media":
            self._send_file(pairip_manifest_apk)
            return
        if p.endswith("/downloads/dl-pairip-dex-1:download") and parsed.query == "alt=media":
            self._send_file(pairip_dex_apk)
            return

        self._send_json(404, {"error": {"message": f"unexpected path: {self.path}"}})

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w", encoding="utf-8") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
PY
SERVER_PID=$!

for _ in $(seq 1 50); do
    [[ -s "${PORT_FILE}" ]] && break
    sleep 0.1
done
[[ -s "${PORT_FILE}" ]] || { echo "Mock server did not start." >&2; exit 1; }
PORT="$(cat "${PORT_FILE}")"
API_BASE="http://127.0.0.1:${PORT}/androidpublisher/v3"
UPLOAD_API_BASE="http://127.0.0.1:${PORT}/upload/androidpublisher/v3"
TOKEN_URL="http://127.0.0.1:${PORT}/token"

# Test 0: android-publish.bash dry-run works via shared android-play-auth.bash.
cp "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/sample.aab"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   GOOGLE_PLAY_API_BASE="${API_BASE}" \
   GOOGLE_PLAY_UPLOAD_API_BASE="${UPLOAD_API_BASE}" \
   "${PUBLISH_SCRIPT}" \
       --aab "${WORK_DIR}/sample.aab" \
       --track internal \
       --dry-run >/dev/null 2>"${WORK_DIR}/t0.err"; then
    if grep -q "Dry run: versionCode 3600 staged on 'internal'" "${WORK_DIR}/t0.err"; then
        pass "android-publish dry-run authenticates and stages via shared auth helper"
    else
        fail "android-publish dry-run" "unexpected stderr: $(cat "${WORK_DIR}/t0.err")"
    fi
else
    fail "android-publish dry-run" "$(cat "${WORK_DIR}/t0.err")"
fi

# publish WANT_EXIT WANT_TEXT WANT_REQUESTS LABEL ARGS...
# Runs android-publish.bash and compares the calls that changed the edit, one per line,
# without the paths' common prefix.
publish() {
    local want_exit="$1" want_text="$2" want_requests="$3" label="$4" out code=0 requests
    shift 4
    : > "${WORK_DIR}/requests.log"
    out="$(GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
        GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
        GOOGLE_PLAY_API_BASE="${API_BASE}" \
        GOOGLE_PLAY_UPLOAD_API_BASE="${UPLOAD_API_BASE}" \
        "${PUBLISH_SCRIPT}" "$@" 2>&1)" || code=$?
    requests="$(sed -E 's# /[^ ]*/edits/edit-1# #; s# +$##' "${WORK_DIR}/requests.log")"
    if [[ "${code}" -eq "${want_exit}" && "${out}" == *"${want_text}"* && "${requests}" == "${want_requests}" ]]; then
        pass "${label}"
    else
        fail "${label}" "wanted exit ${want_exit}, '${want_text}' and these calls:
${want_requests}
got exit ${code}, '${out}' and:
${requests}"
    fi
}
release() {
    printf 'PUT /tracks/%s {"track":"%s","releases":[{"versionCodes":["3600"],"status":"completed"%s}]}' "$1" "$1" "${2:-}"
}
REVIEWED_COMMIT='POST :commit?changesInReviewBehavior=ERROR_IF_IN_REVIEW'

publish 0 "Published versionCode 3600 to 'internal'" "POST /bundles?uploadType=media
$(release internal)
POST :commit" "internal alone uploads and commits as before" \
    --aab "${WORK_DIR}/sample.aab" --track internal

publish 0 "Published versionCode 3600 to 'internal,alpha,beta'" "POST /bundles?uploadType=media
$(release internal)
$(release alpha)
$(release beta)
${REVIEWED_COMMIT}" "several tracks share one upload and one commit" \
    --aab "${WORK_DIR}/sample.aab" --track "internal, alpha,beta"

printf -- '- Voice rooms work\n- "Quotes" too\n' > "${WORK_DIR}/notes.txt"
NOTES_JSON=',"releaseNotes":[{"language":"en-US","text":"- Voice rooms work\n- \"Quotes\" too"}]'
publish 0 "Published versionCode 3600 to 'alpha,beta'" "$(release alpha "${NOTES_JSON}")
$(release beta "${NOTES_JSON}")
${REVIEWED_COMMIT}" "an uploaded version is promoted with its notes and no upload" \
    --version-code 3600 --track alpha,beta --notes-file "${WORK_DIR}/notes.txt"

: > "${WORK_DIR}/empty.txt"
publish 0 "Published versionCode 3600" "$(release alpha)
${REVIEWED_COMMIT}" "an empty notes file publishes without notes" \
    --version-code 3600 --track alpha --notes-file "${WORK_DIR}/empty.txt"

touch "${WORK_DIR}/in-review"
publish 0 "Skipped" "$(release alpha)
${REVIEWED_COMMIT}
DELETE" "a promotion during a review is skipped and abandoned" \
    --version-code 3600 --track alpha

publish 1 "Nothing was published" "POST /bundles?uploadType=media
$(release internal)
$(release alpha)
${REVIEWED_COMMIT}
DELETE" "a fresh upload during a review fails" \
    --aab "${WORK_DIR}/sample.aab" --track internal,alpha

publish 0 "Published versionCode 3600 to 'internal'" "POST /bundles?uploadType=media
$(release internal)
POST :commit" "internal alone still publishes during a review" \
    --aab "${WORK_DIR}/sample.aab" --track internal
rm "${WORK_DIR}/in-review"

# 501 characters, more bytes than that, and one character over Play's limit.
printf 'é%.0s' $(seq 501) > "${WORK_DIR}/long.txt"
publish 1 "501 characters" "" "notes over 500 characters are refused" \
    --version-code 3600 --track alpha --notes-file "${WORK_DIR}/long.txt"
printf 'é%.0s' $(seq 500) > "${WORK_DIR}/fits.txt"
publish 0 "Published versionCode 3600" "$(release alpha ",\"releaseNotes\":[{\"language\":\"en-US\",\"text\":\"$(cat "${WORK_DIR}/fits.txt")\"}]")
${REVIEWED_COMMIT}" "500 characters fit however many bytes they are" \
    --version-code 3600 --track alpha --notes-file "${WORK_DIR}/fits.txt"
publish 1 "unknown track 'gamma'" "" "an unknown track in the list is refused" \
    --version-code 3600 --track alpha,gamma
publish 1 "not a versionCode" "" "a version is refused where a versionCode belongs" \
    --version-code 0.36.0 --track alpha

# Test 1: Poll until ready (404 -> empty list -> ready), download, verify cert, write both APKs and checksums.
OUT1="${WORK_DIR}/out1"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version v0.36.0 \
       --version-code 3600 \
       --out-dir "${OUT1}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 10 \
       --poll-interval 0.1 >/dev/null 2>"${WORK_DIR}/t1.err"; then
    if [[ -f "${OUT1}/quark-v0.36.0-universal.apk" \
       && -f "${OUT1}/quark-v0.36.0-universal.apk.sha256" \
       && -f "${OUT1}/quark-android-universal.apk" \
       && -f "${OUT1}/quark-android-universal.apk.sha256" \
       && -f "${OUT1}/SHA256SUMS" ]]; then
        if cmp -s "${WORK_DIR}/good.apk" "${OUT1}/quark-v0.36.0-universal.apk" \
           && cmp -s "${WORK_DIR}/good.apk" "${OUT1}/quark-android-universal.apk"; then
            if (cd "${OUT1}" \
                && { sha256sum -c quark-v0.36.0-universal.apk.sha256 >/dev/null 2>&1 || shasum -a 256 -c quark-v0.36.0-universal.apk.sha256 >/dev/null 2>&1; } \
                && { sha256sum -c quark-android-universal.apk.sha256 >/dev/null 2>&1 || shasum -a 256 -c quark-android-universal.apk.sha256 >/dev/null 2>&1; } \
                && { sha256sum -c SHA256SUMS >/dev/null 2>&1 || shasum -a 256 -c SHA256SUMS >/dev/null 2>&1; }); then
                pass "download polls until ready, verifies cert, and writes versioned + latest-alias APKs and valid .sha256 files"
                cat "${OUT1}/quark-v0.36.0-universal.apk.sha256" "${OUT1}/quark-android-universal.apk.sha256" > "${WORK_DIR}/expected.SHA256SUMS"
                if cmp -s "${WORK_DIR}/expected.SHA256SUMS" "${OUT1}/SHA256SUMS"; then
                    pass "SHA256SUMS lists both versioned and latest-alias APK checksums"
                else
                    fail "SHA256SUMS" "expected two-entry SHA256SUMS matching both .sha256 files, got: $(cat "${OUT1}/SHA256SUMS")"
                fi
            else
                fail "download checksum" "checksum verification failed"
            fi
        else
            fail "download bytes" "downloaded APKs do not match source fixture"
        fi
    else
        fail "download outputs" "missing expected output files in ${OUT1}"
    fi
else
    fail "download happy path" "$(cat "${WORK_DIR}/t1.err")"
fi

# Test 2: Dry run succeeds without writing files and lists both APK outputs.
OUT2="${WORK_DIR}/out2"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.0 \
       --version-code 3600 \
       --out-dir "${OUT2}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 5 \
       --poll-interval 0.1 \
       --dry-run >/dev/null 2>"${WORK_DIR}/t2.err"; then
    if [[ ! -d "${OUT2}" ]] \
       && grep -q "quark-v0.36.0-universal.apk" "${WORK_DIR}/t2.err" \
       && grep -q "quark-android-universal.apk" "${WORK_DIR}/t2.err"; then
        pass "dry-run checks Play API without writing output files"
    else
        fail "dry-run" "unexpected output directory or stderr: $(cat "${WORK_DIR}/t2.err")"
    fi
else
    fail "dry-run" "$(cat "${WORK_DIR}/t2.err")"
fi

# Test 3: apksigner code path verifies matching cert and rejects mismatched cert.
SHIM_BIN="${WORK_DIR}/shim-bin"
mkdir -p "${SHIM_BIN}"
cat > "${SHIM_BIN}/apksigner" <<'SHIM'
#! /usr/bin/env bash
set -euo pipefail
# Emulates `apksigner verify --print-certs <apk>` using keytool for test coverage.
apk="${@: -1}"
fp="$(keytool -printcert -jarfile "${apk}" | sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9A-Fa-f:]+).*/\1/p' | head -1 | tr -d ':' | tr '[:upper:]' '[:lower:]')"
echo "Signer #1 certificate SHA-256 digest: ${fp}"
SHIM
chmod +x "${SHIM_BIN}/apksigner"

OUT3="${WORK_DIR}/out3"
if PATH="${SHIM_BIN}:${PATH}" \
   GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.0 \
       --version-code 3600 \
       --out-dir "${OUT3}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 5 \
       --poll-interval 0.1 >/dev/null 2>"${WORK_DIR}/t3.err"; then
    if grep -q "Verified APK signing certificate via apksigner" "${WORK_DIR}/t3.err"; then
        pass "apksigner verification path succeeds on matching certificate"
    else
        fail "apksigner path" "expected apksigner log line, got: $(cat "${WORK_DIR}/t3.err")"
    fi
else
    fail "apksigner path" "$(cat "${WORK_DIR}/t3.err")"
fi

# Test 4: Mismatched signing certificate fails and writes no files.
OUT4="${WORK_DIR}/out4"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.1 \
       --version-code 3601 \
       --out-dir "${OUT4}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 2 \
       --poll-interval 0.1 >/dev/null 2>"${WORK_DIR}/t4.err"; then
    fail "bad cert rejection" "expected failure on mismatched signing certificate"
else
    if grep -q "does not match expected Play deployment certificate" "${WORK_DIR}/t4.err" && [[ ! -e "${OUT4}" ]]; then
        pass "mismatched signing certificate is rejected before writing output"
    else
        fail "bad cert rejection" "unexpected error or output written: $(cat "${WORK_DIR}/t4.err")"
    fi
fi

# Test 5: Unsigned APK fails and writes no files.
OUT5="${WORK_DIR}/out5"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.2 \
       --version-code 3602 \
       --out-dir "${OUT5}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 2 \
       --poll-interval 0.1 >/dev/null 2>"${WORK_DIR}/t5.err"; then
    fail "unsigned APK rejection" "expected failure on unsigned APK"
else
    if [[ ! -e "${OUT5}" ]]; then
        pass "unsigned APK is rejected before writing output"
    else
        fail "unsigned APK rejection" "unexpected output directory created"
    fi
fi

# Test 6: Missing universal APK fails after polling timeout.
OUT6="${WORK_DIR}/out6"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.3 \
       --version-code 3603 \
       --out-dir "${OUT6}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 1 \
       --poll-interval 0.2 >/dev/null 2>"${WORK_DIR}/t6.err"; then
    fail "missing universal APK" "expected timeout failure when universal APK never appears"
else
    if grep -q "timed out" "${WORK_DIR}/t6.err" && [[ ! -e "${OUT6}" ]]; then
        pass "missing universal APK times out cleanly"
    else
        fail "missing universal APK" "unexpected stderr: $(cat "${WORK_DIR}/t6.err")"
    fi
fi

# Test 7: Fatal HTTP 403 fails immediately without waiting out poll timeout.
t7_start="$(date +%s)"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.4 \
       --version-code 3604 \
       --out-dir "${WORK_DIR}/out7" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 30 \
       --poll-interval 5 >/dev/null 2>"${WORK_DIR}/t7.err"; then
    fail "403 fast failure" "expected failure on HTTP 403"
else
    t7_elapsed=$(( $(date +%s) - t7_start ))
    if [[ "${t7_elapsed}" -lt 5 ]] && grep -q "HTTP 403" "${WORK_DIR}/t7.err"; then
        pass "HTTP 403 fails immediately without polling (${t7_elapsed}s)"
    else
        fail "403 fast failure" "took ${t7_elapsed}s, stderr: $(cat "${WORK_DIR}/t7.err")"
    fi
fi

# Test 7b: Play-signed APK carrying com.pairip / CHECK_LICENSE in binary UTF-16LE AndroidManifest.xml fails (#6019).
OUT_PAIRIP1="${WORK_DIR}/out-pairip-1"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.5 \
       --version-code 3605 \
       --out-dir "${OUT_PAIRIP1}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 2 \
       --poll-interval 0.1 >/dev/null 2>"${WORK_DIR}/t7b.err"; then
    fail "pairip manifest rejection" "expected failure on APK carrying com.pairip in AndroidManifest.xml"
else
    if [[ ! -e "${OUT_PAIRIP1}" ]] \
       && grep -q "com.pairip.application.Application" "${WORK_DIR}/t7b.err" \
       && grep -q "com.pairip.licensecheck.LicenseActivity" "${WORK_DIR}/t7b.err" \
       && grep -q "com.android.vending.CHECK_LICENSE" "${WORK_DIR}/t7b.err" \
       && grep -qi "automatic protection" "${WORK_DIR}/t7b.err"; then
        pass "Play-signed APK carrying com.pairip in AndroidManifest.xml is rejected before writing output"
    else
        fail "pairip manifest rejection" "unexpected error or output written: $(cat "${WORK_DIR}/t7b.err")"
    fi
fi

# Test 7c: Play-signed APK carrying com.pairip in DEX / native library entries fails (#6019).
OUT_PAIRIP2="${WORK_DIR}/out-pairip-2"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.6 \
       --version-code 3606 \
       --out-dir "${OUT_PAIRIP2}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 2 \
       --poll-interval 0.1 >/dev/null 2>"${WORK_DIR}/t7c.err"; then
    fail "pairip dex/lib rejection" "expected failure on APK carrying com.pairip in DEX/lib entries"
else
    if [[ ! -e "${OUT_PAIRIP2}" ]] \
       && grep -q "classes2.dex" "${WORK_DIR}/t7c.err" \
       && grep -q "libpairipcore.so" "${WORK_DIR}/t7c.err"; then
        pass "Play-signed APK carrying com.pairip in DEX or native libraries is rejected before writing output"
    else
        fail "pairip dex/lib rejection" "unexpected error or output written: $(cat "${WORK_DIR}/t7c.err")"
    fi
fi

# The workflow keeps and attaches every file the script writes, and the documented
# Obtainium filter picks the versioned APK alone (excluding quark-android-universal.apk).
WORKFLOW="${REPO_ROOT}/.github/workflows/release-android.yml"
for asset in \
    'quark-v*-universal.apk' \
    'quark-v*-universal.apk.sha256' \
    'quark-android-universal.apk' \
    'quark-android-universal.apk.sha256' \
    'SHA256SUMS'; do
    # Once in the artifact upload, once in `gh release upload`.
    count="$(tr -d '\\' < "${WORKFLOW}" | sed 's/[[:space:]]//g' | grep -cxF "build/android-play-release/${asset}" || true)"
    if [[ "${count}" -eq 2 ]]; then
        pass "release-android.yml publishes ${asset}"
    else
        fail "release-android.yml ${asset}" "expected 2 uploads, found ${count}"
    fi
done

OBTAINIUM_REGEX="$(sed -nE 's/^[[:space:]]*(quark-v.*apk\$)$/\1/p' "${REPO_ROOT}/README.md")"
if [[ -n "${OBTAINIUM_REGEX}" ]] && grep -Eq "${OBTAINIUM_REGEX}" <<< "quark-android-universal.apk"; then
    fail "Obtainium alias isolation" "'${OBTAINIUM_REGEX}' unexpectedly matched quark-android-universal.apk"
elif [[ -n "${OBTAINIUM_REGEX}" ]]; then
    pass "quark-android-universal.apk does not match Obtainium's versioned filter"
else
    fail "Obtainium alias isolation" "no Obtainium regex found in README.md"
fi

matched="$(find "${OUT1}" -type f -exec basename {} \; 2>/dev/null | grep -E "${OBTAINIUM_REGEX:-no regex in README}" || true)"
if [[ "${matched}" == "quark-v0.36.0-universal.apk" ]]; then
    pass "README's Obtainium filter matches only the versioned APK"
else
    fail "Obtainium filter" "'${OBTAINIUM_REGEX}' matched '${matched}'"
fi

for doc in "${REPO_ROOT}/README.md" "${REPO_ROOT}/docs/android-release.md"; do
    doc_rel="${doc#"${REPO_ROOT}/"}"
    if python3 - "${doc}" "${OBTAINIUM_REGEX}" <<'PY'
import json
import re
import sys
import urllib.parse

doc_path, expected_regex = sys.argv[1], sys.argv[2]
text = open(doc_path, encoding="utf-8").read()
assert "https://github.com/autobutler-org/quark/releases/latest/download/quark-android-universal.apk" in text, "missing latest-APK URL"
m = re.search(r"https://apps\.obtainium\.imranr\.dev/redirect\?r=([^\s)\"'>]+)", text)
assert m, "missing one-tap Obtainium link"
r_param = urllib.parse.parse_qs(urllib.parse.urlparse(m.group(0)).query)["r"][0]
assert r_param.startswith("obtainium://app/"), f"unexpected r param: {r_param}"
outer = json.loads(urllib.parse.unquote(r_param.removeprefix("obtainium://app/")))
assert outer.get("id") == "org.autobutler.quark", f"unexpected id: {outer.get('id')}"
assert outer.get("url") == "https://github.com/autobutler-org/quark", f"unexpected url: {outer.get('url')}"
inner = json.loads(outer["additionalSettings"])
assert inner.get("apkFilterRegEx") == expected_regex, f"unexpected apkFilterRegEx: {inner.get('apkFilterRegEx')}"
PY
    then
        pass "${doc_rel} carries valid one-tap Obtainium link and permanent latest-APK URL"
    else
        fail "${doc_rel} Obtainium/latest-APK links" "missing or malformed one-tap Obtainium or latest-APK URL"
    fi
done

# Test 8: check-android-foss.bash passes on the real repository.
if "${FOSS_SCRIPT}" "${REPO_ROOT}" >/dev/null 2>"${WORK_DIR}/t8.err"; then
    pass "check-android-foss passes on repo"
else
    fail "check-android-foss repo" "$(cat "${WORK_DIR}/t8.err")"
fi

make_clean_fixture() {
    local dir="$1"
    rm -rf "${dir}"
    mkdir -p "${dir}/android/app"
    cat > "${dir}/pubspec.yaml" <<'YAML'
name: quark_fixture
dependencies:
  # No firebase_core or play-services here.
  flutter:
    sdk: flutter
YAML
    cat > "${dir}/pubspec.lock" <<'YAML'
packages:
  http:
    dependency: "direct main"
    version: "1.5.0"
YAML
    cat > "${dir}/android/app/build.gradle.kts" <<'KTS'
// Keeps com.google.gms out of the Android build.
plugins {
    id("com.android.application")
}
KTS
    cat > "${dir}/android/app/gradle.lockfile" <<'LOCK'
# Valid open-source Google libraries are allowed.
com.google.code.gson:gson:2.13.2=releaseRuntimeClasspath
com.google.guava:guava:33.3.1-android=releaseRuntimeClasspath
LOCK
}

# Test 9: Clean fixture with OSS Google libraries and comments passes.
FIXTURE="${WORK_DIR}/foss-fixture"
make_clean_fixture "${FIXTURE}"
if "${FOSS_SCRIPT}" "${FIXTURE}" >/dev/null 2>"${WORK_DIR}/t9.err"; then
    pass "check-android-foss allows comments and OSS Google libraries"
else
    fail "check-android-foss clean fixture" "$(cat "${WORK_DIR}/t9.err")"
fi

# Test 10: Synthetic firebase_core in pubspec.yaml fails.
make_clean_fixture "${FIXTURE}"
printf '  firebase_core: ^3.0.0\n' >> "${FIXTURE}/pubspec.yaml"
if "${FOSS_SCRIPT}" "${FIXTURE}" >/dev/null 2>"${WORK_DIR}/t10.err"; then
    fail "check-android-foss firebase_core" "expected failure on firebase_core in pubspec.yaml"
else
    pass "check-android-foss rejects firebase_core in pubspec.yaml"
fi

# Test 11: Synthetic firebase_messaging in pubspec.lock fails.
make_clean_fixture "${FIXTURE}"
printf '  firebase_messaging:\n    version: "15.0.0"\n' >> "${FIXTURE}/pubspec.lock"
if "${FOSS_SCRIPT}" "${FIXTURE}" >/dev/null 2>"${WORK_DIR}/t11.err"; then
    fail "check-android-foss pubspec.lock" "expected failure on firebase_messaging in pubspec.lock"
else
    pass "check-android-foss rejects firebase_messaging in pubspec.lock"
fi

# Test 12: Synthetic com.google.gms in android/app/build.gradle.kts fails.
make_clean_fixture "${FIXTURE}"
printf 'apply(plugin = "com.google.gms.google-services")\n' >> "${FIXTURE}/android/app/build.gradle.kts"
if "${FOSS_SCRIPT}" "${FIXTURE}" >/dev/null 2>"${WORK_DIR}/t12.err"; then
    fail "check-android-foss com.google.gms" "expected failure on com.google.gms in build.gradle.kts"
else
    pass "check-android-foss rejects com.google.gms in android/app/build.gradle.kts"
fi

# Test 13: Synthetic play-services in android/app/gradle.lockfile fails.
make_clean_fixture "${FIXTURE}"
printf 'com.google.android.gms:play-services-base:18.5.0=releaseRuntimeClasspath\n' >> "${FIXTURE}/android/app/gradle.lockfile"
if "${FOSS_SCRIPT}" "${FIXTURE}" >/dev/null 2>"${WORK_DIR}/t13.err"; then
    fail "check-android-foss play-services" "expected failure on play-services in gradle.lockfile"
else
    pass "check-android-foss rejects play-services in android/app/gradle.lockfile"
fi

# Test 14: Synthetic android/app/google-services.json fails.
make_clean_fixture "${FIXTURE}"
printf '{}\n' > "${FIXTURE}/android/app/google-services.json"
if "${FOSS_SCRIPT}" "${FIXTURE}" >/dev/null 2>"${WORK_DIR}/t14.err"; then
    fail "check-android-foss google-services.json" "expected failure on google-services.json"
else
    pass "check-android-foss rejects android/app/google-services.json"
fi

if [[ "${failures}" -ne 0 ]]; then
    echo "test-android-distribution: ${failures} failed" >&2
    exit 1
fi

echo "test-android-distribution: all passed"

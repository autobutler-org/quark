#! /usr/bin/env bash

# Automated tests for Android direct-distribution scripts (#1602, #6053):
#   - scripts/android-play-auth.bash (via android-download-play-apk.bash)
#   - scripts/android-download-play-apk.bash (polling, download, cert check, checksum)
#   - scripts/android-publish-fdroid-repo.bash (hermetic stub-fdroid repo build, signing, upload order)
#   - scripts/check-android-foss.bash (real repo + synthetic positive/negative fixtures)
#
# Uses a local Python mock Play Developer API + OAuth2 token server and real
# keytool/jarsigner-signed ZIP fixtures, so nothing touches the network.
# cspell:words armeabi bundletool DEVNULL digestalg drawables fdroid fdroidrepos fdroidserver genrsa getcwd getsize gson hashlib hexdigest IMODE isdigit isfile jarsigner keydname keystorepass Lcom libpairipcore licensecheck listdir mdpi noprompt pairip PKCS rawfile removeprefix repo_keyalias rfile sdkmanager sigalg storetype testpass tsnetbridge urllib urlparse urlsafe wfile writestr

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DOWNLOAD_SCRIPT="${REPO_ROOT}/scripts/android-download-play-apk.bash"
PUBLISH_SCRIPT="${REPO_ROOT}/scripts/android-publish.bash"
FDROID_SCRIPT="${REPO_ROOT}/scripts/android-publish-fdroid-repo.bash"
FOSS_SCRIPT="${REPO_ROOT}/scripts/check-android-foss.bash"
PAGE_SIZE_SCRIPT="${REPO_ROOT}/scripts/check-android-page-size.bash"
CI_NDK_SCRIPT="${REPO_ROOT}/scripts/ci-android-ndk.bash"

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

python3 - "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/pairip-manifest.apk" "${WORK_DIR}/pairip-dex.apk" "${WORK_DIR}/missing-icons.apk" <<'PY'
import sys, zipfile

unsigned_apk, pairip_manifest_apk, pairip_dex_apk, missing_icons_apk = sys.argv[1:5]

def utf16_entry(text: str) -> bytes:
    return len(text).to_bytes(2, "little") + text.encode("utf-16-le") + b"\x00\x00"

MEDIA_ICONS = (
    "audio_service_fast_forward",
    "audio_service_fast_rewind",
    "audio_service_pause",
    "audio_service_play_arrow",
    "audio_service_skip_next",
    "audio_service_skip_previous",
    "audio_service_stop",
)

def write_media_icons(zf: zipfile.ZipFile, exclude=()) -> None:
    for icon in MEDIA_ICONS:
        if icon not in exclude:
            zf.writestr(f"res/drawable-mdpi-v4/{icon}.png", b"\x89PNG-dummy")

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
    write_media_icons(zf)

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
    write_media_icons(zf)

with zipfile.ZipFile(pairip_dex_apk, "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("AndroidManifest.xml", clean_manifest)
    zf.writestr("classes.dex", b"dummy-dex")
    zf.writestr("classes2.dex", b"dex\n035\x00Lcom/pairip/licensecheck/LicenseClient;\x00")
    zf.writestr("lib/arm64-v8a/libpairipcore.so", b"\x7fELF-dummy")
    write_media_icons(zf)

# Emulates a shrunk release APK where R8 stripped dynamically resolved
# audio_service media notification icons (#6000, #6006).
with zipfile.ZipFile(missing_icons_apk, "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("AndroidManifest.xml", clean_manifest)
    zf.writestr("classes.dex", b"dummy-dex")
    write_media_icons(zf, exclude=("audio_service_play_arrow", "audio_service_skip_next"))
PY

cp "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/good.apk"
cp "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/wrong.apk"

jarsigner -keystore "${WORK_DIR}/good.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/good.apk" good >/dev/null 2>&1
jarsigner -keystore "${WORK_DIR}/good.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/pairip-manifest.apk" good >/dev/null 2>&1
jarsigner -keystore "${WORK_DIR}/good.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/pairip-dex.apk" good >/dev/null 2>&1
jarsigner -keystore "${WORK_DIR}/good.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/missing-icons.apk" good >/dev/null 2>&1
jarsigner -keystore "${WORK_DIR}/wrong.jks" -storepass testpass -keypass testpass \
    -sigalg SHA256withRSA -digestalg SHA-256 "${WORK_DIR}/wrong.apk" wrong >/dev/null 2>&1

# 3. Start local mock OAuth2 + Play Developer API v3 HTTP server.
PORT_FILE="${WORK_DIR}/server.port"
python3 - "${PORT_FILE}" "${WORK_DIR}/good.apk" "${WORK_DIR}/wrong.apk" "${WORK_DIR}/unsigned.apk" "${WORK_DIR}/pairip-manifest.apk" "${WORK_DIR}/pairip-dex.apk" "${WORK_DIR}/missing-icons.apk" "${GOOD_FP}" "${WORK_DIR}" <<'PY' &
import base64
import http.server
import json
import os
import sys
import urllib.parse

port_file, good_apk, wrong_apk, unsigned_apk, pairip_manifest_apk, pairip_dex_apk, missing_icons_apk, good_fp, work_dir = sys.argv[1:10]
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

        if p == "/androidpublisher/v3/applications/org.autobutler.quark/generatedApks/3607":
            self._send_json(200, {
                "generatedApks": [{
                    "certificateSha256Fingerprint": good_fp,
                    "generatedUniversalApk": {"downloadId": "dl-missing-icons-1"},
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
        if p.endswith("/downloads/dl-missing-icons-1:download") and parsed.query == "alt=media":
            self._send_file(missing_icons_apk)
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
python3 - "${WORK_DIR}/sample.aab" "${WORK_DIR}/bad-4kb.aab" <<'PY'
import struct
import sys
import zipfile

good_aab, bad_aab = sys.argv[1:3]

def minimal_elf64(p_align: int, p_offset: int = 0, virtual_addr: int = 0) -> bytes:
    e_ident = b"\x7fELF" + bytes([2, 1, 1]) + (b"\x00" * 9)
    hdr = struct.pack(
        "<2HI3QI6H",
        3,      # ET_DYN
        183,    # EM_AARCH64
        1,      # EV_CURRENT
        0,      # entry
        64,     # program header offset
        0,      # section header offset
        0,      # flags
        64,     # ELF header size
        56,     # program header entry size
        1,      # program header count
        0,      # section header entry size
        0,      # section header count
        0,      # section name string table index
    )
    prog_header = struct.pack(
        "<2I6Q",
        1,          # PT_LOAD
        5,          # PF_R | PF_X
        p_offset,
        virtual_addr,
        virtual_addr,
        120,
        120,
        p_align,
    )
    return e_ident + hdr + prog_header

with zipfile.ZipFile(good_aab, "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("base/lib/arm64-v8a/libtsnetbridge.so", minimal_elf64(0x4000))
    zf.writestr("base/lib/x86_64/libtsnetbridge.so", minimal_elf64(0x4000))

with zipfile.ZipFile(bad_aab, "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("base/lib/arm64-v8a/libtsnetbridge.so", minimal_elf64(0x1000))
PY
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

# Test 7d: Play-signed APK missing audio_service media notification drawables fails (#6000, #6006).
OUT_ICONS="${WORK_DIR}/out-missing-icons"
if GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="${SA_JSON}" \
   GOOGLE_PLAY_TOKEN_URL="${TOKEN_URL}" \
   "${DOWNLOAD_SCRIPT}" \
       --version 0.36.7 \
       --version-code 3607 \
       --out-dir "${OUT_ICONS}" \
       --api-base "${API_BASE}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --poll-seconds 2 \
       --poll-interval 0.1 >/dev/null 2>"${WORK_DIR}/t7d.err"; then
    fail "missing media notification icons rejection" "expected failure on APK missing audio_service_* drawables"
else
    if [[ ! -e "${OUT_ICONS}" ]] \
       && grep -q "audio_service_play_arrow" "${WORK_DIR}/t7d.err" \
       && grep -q "audio_service_skip_next" "${WORK_DIR}/t7d.err" \
       && grep -q "keep.xml" "${WORK_DIR}/t7d.err"; then
        pass "Play-signed APK missing audio_service media notification icons is rejected before writing output"
    else
        fail "missing media notification icons rejection" "unexpected error or output written: $(cat "${WORK_DIR}/t7d.err")"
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

# Hermetic stub `fdroid`, `aws`, and `az` executables for F-Droid repository tests (#6053).
FDROID_STUB_BIN="${WORK_DIR}/fdroid-stub-bin"
mkdir -p "${FDROID_STUB_BIN}"

cat > "${FDROID_STUB_BIN}/fdroid" <<'STUB'
#! /usr/bin/env python3
import hashlib
import json
import os
import stat
import subprocess
import sys
import zipfile

if len(sys.argv) < 2 or sys.argv[1] != "update":
    sys.stderr.write(f"stub fdroid: expected 'update', got {sys.argv[1:]}\n")
    sys.exit(2)

cwd = os.getcwd()
config_path = os.path.join(cwd, "config.yml")
if not os.path.isfile(config_path):
    sys.stderr.write("stub fdroid: missing config.yml\n")
    sys.exit(1)

mode = stat.S_IMODE(os.stat(config_path).st_mode)
if mode != 0o600:
    sys.stderr.write(f"stub fdroid: config.yml permissions must be 0600, got {oct(mode)}\n")
    sys.exit(1)

cfg = {}
with open(config_path, encoding="utf-8") as fh:
    for raw in fh:
        line = raw.strip()
        if not line or line.startswith("#") or ":" not in line:
            continue
        k, v = line.split(":", 1)
        v = v.strip()
        if v.startswith('"'):
            cfg[k.strip()] = json.loads(v)
        elif v.isdigit():
            cfg[k.strip()] = int(v)
        else:
            cfg[k.strip()] = v

for req in (
    "repo_url",
    "repo_name",
    "repo_icon",
    "repo_description",
    "keystore",
    "repo_keyalias",
    "keystorepass",
    "keypass",
):
    if not cfg.get(req):
        sys.stderr.write(f"stub fdroid: missing '{req}' in config.yml\n")
        sys.exit(1)

meta_path = os.path.join(cwd, "metadata", "org.autobutler.quark.yml")
if not os.path.isfile(meta_path):
    sys.stderr.write("stub fdroid: missing metadata/org.autobutler.quark.yml\n")
    sys.exit(1)
meta_text = open(meta_path, encoding="utf-8").read()
for token in ("License: MIT-0", "Name: Quark", "Summary:", "Description:"):
    if token not in meta_text:
        sys.stderr.write(f"stub fdroid: metadata missing '{token}'\n")
        sys.exit(1)

for line in meta_text.splitlines():
    if line.startswith("Summary:"):
        summary = line.split(":", 1)[1].strip()
        if not summary or len(summary) > 80:
            sys.stderr.write(f"stub fdroid: invalid Summary length ({len(summary)})\n")
            sys.exit(1)

app_icon = os.path.join(cwd, "metadata", "org.autobutler.quark", "en-US", "images", "icon.png")
repo_icon = os.path.join(cwd, "repo", "icons", str(cfg["repo_icon"]))
for icon_path in (app_icon, repo_icon):
    if not os.path.isfile(icon_path) or os.path.getsize(icon_path) == 0:
        sys.stderr.write(f"stub fdroid: missing or empty icon {icon_path}\n")
        sys.exit(1)

repo_dir = os.path.join(cwd, "repo")
apks = sorted(f for f in os.listdir(repo_dir) if f.endswith(".apk"))
if not apks:
    sys.stderr.write("stub fdroid: no APKs in repo/\n")
    sys.exit(1)

packages_v1 = []
versions_v2 = {}
for apk_name in apks:
    apk_full = os.path.join(repo_dir, apk_name)
    apk_bytes = open(apk_full, "rb").read()
    apk_sha = hashlib.sha256(apk_bytes).hexdigest()
    packages_v1.append({
        "apkName": apk_name,
        "hash": apk_sha,
        "hashType": "sha256",
        "packageName": "org.autobutler.quark",
        "size": len(apk_bytes),
    })
    versions_v2[apk_sha] = {
        "file": {"name": f"/{apk_name}", "sha256": apk_sha, "size": len(apk_bytes)},
    }

index_v1_json = json.dumps({
    "repo": {
        "name": cfg["repo_name"],
        "address": cfg["repo_url"],
        "icon": cfg["repo_icon"],
        "description": cfg["repo_description"],
    },
    "apps": [{
        "packageName": "org.autobutler.quark",
        "name": "Quark",
        "license": "MIT-0",
    }],
    "packages": {"org.autobutler.quark": packages_v1},
}, indent=2)

index_v2_bytes = json.dumps({
    "repo": {
        "name": {"en-US": cfg["repo_name"]},
        "address": cfg["repo_url"],
        "description": {"en-US": cfg["repo_description"]},
        "icon": {"en-US": {"name": f"/icons/{cfg['repo_icon']}"}},
    },
    "packages": {
        "org.autobutler.quark": {
            "metadata": {
                "name": {"en-US": "Quark"},
                "license": "MIT-0",
            },
            "versions": versions_v2,
        },
    },
}, indent=2).encode("utf-8")

index_v2_path = os.path.join(repo_dir, "index-v2.json")
with open(index_v2_path, "wb") as fh:
    fh.write(index_v2_bytes)

entry_json = json.dumps({
    "timestamp": 1700000000000,
    "version": 20002,
    "index": {
        "name": "/index-v2.json",
        "sha256": hashlib.sha256(index_v2_bytes).hexdigest(),
        "size": len(index_v2_bytes),
        "numPackages": 1,
    },
}, indent=2)

def write_and_sign_jar(jar_path: str, member_name: str, content: str) -> None:
    with zipfile.ZipFile(jar_path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(member_name, content)
    subprocess.run([
        "jarsigner",
        "-keystore", str(cfg["keystore"]),
        "-storepass", str(cfg["keystorepass"]),
        "-keypass", str(cfg["keypass"]),
        "-sigalg", "SHA256withRSA",
        "-digestalg", "SHA-256",
        jar_path,
        str(cfg["repo_keyalias"]),
    ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

write_and_sign_jar(os.path.join(repo_dir, "index-v1.jar"), "index-v1.json", index_v1_json)
write_and_sign_jar(os.path.join(repo_dir, "entry.jar"), "entry.json", entry_json)
STUB
chmod +x "${FDROID_STUB_BIN}/fdroid"

cat > "${FDROID_STUB_BIN}/aws" <<'STUB'
#! /usr/bin/env bash
set -euo pipefail
echo "aws $*" >> "${FDROID_TEST_UPLOAD_LOG}"
STUB
chmod +x "${FDROID_STUB_BIN}/aws"

cat > "${FDROID_STUB_BIN}/az" <<'STUB'
#! /usr/bin/env bash
set -euo pipefail
# Record arguments while redacting the SAS token value if any test inspects stdout,
# and list the files present in --source at the time upload-batch is invoked.
src=""
dest_path=""
prev=""
for arg in "$@"; do
    if [[ "${prev}" == "--source" ]]; then src="${arg}"; fi
    if [[ "${prev}" == "--destination-path" ]]; then dest_path="${arg}"; fi
    prev="${arg}"
done
files=""
if [[ -n "${src}" && -d "${src}" ]]; then
    files="$(cd "${src}" && find . -type f | sed 's#^\./##' | sort | paste -sd ',' -)"
fi
echo "az dest=${dest_path} files=${files}" >> "${FDROID_TEST_UPLOAD_LOG}"
STUB
chmod +x "${FDROID_STUB_BIN}/az"

# Test 15: android-publish-fdroid-repo.bash --local-only with ephemeral keystore.
FDROID_OUT1="${WORK_DIR}/fdroid-out1"
if PATH="${FDROID_STUB_BIN}:${PATH}" \
   "${FDROID_SCRIPT}" \
       --apk "${OUT1}/quark-v0.36.0-universal.apk" \
       --version 0.36.0 \
       --out-dir "${FDROID_OUT1}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --local-only >"${WORK_DIR}/t15.out" 2>"${WORK_DIR}/t15.err"; then
    jar_fp="$(keytool -printcert -jarfile "${FDROID_OUT1}/repo/index-v1.jar" 2>/dev/null \
        | sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9A-Fa-f:]+).*/\1/p' | head -1 | tr -d ':' | tr '[:lower:]' '[:upper:]')"
    if [[ -f "${FDROID_OUT1}/repo/index-v1.jar" \
       && -f "${FDROID_OUT1}/repo/entry.jar" \
       && -f "${FDROID_OUT1}/repo/index-v2.json" \
       && -f "${FDROID_OUT1}/metadata/org.autobutler.quark.yml" \
       && -n "${jar_fp}" ]] \
       && cmp -s "${OUT1}/quark-v0.36.0-universal.apk" "${FDROID_OUT1}/repo/quark-v0.36.0-universal.apk" \
       && cmp -s "${REPO_ROOT}/assets/quark.png" "${FDROID_OUT1}/repo/icons/icon.png" \
       && cmp -s "${REPO_ROOT}/assets/quark.png" "${FDROID_OUT1}/metadata/org.autobutler.quark/en-US/images/icon.png" \
       && ! grep -qE 'keystorepass|keypass' "${FDROID_OUT1}/config.yml" \
       && grep -q "fdroidrepos://quark.releases.autobutler.org/fdroid/repo?fingerprint=${jar_fp}" "${WORK_DIR}/t15.out" "${WORK_DIR}/t15.err"; then
        pass "android-publish-fdroid-repo --local-only builds & signs index with ephemeral keystore and preserves Play APK"
    else
        fail "fdroid --local-only ephemeral" "missing outputs, scrubbed config, or fingerprint; jar_fp=${jar_fp}, stderr=$(cat "${WORK_DIR}/t15.err")"
    fi
else
    fail "fdroid --local-only ephemeral" "$(cat "${WORK_DIR}/t15.err" 2>/dev/null || echo 'script failed')"
fi

# Test 16: android-publish-fdroid-repo.bash --local-only with provided PKCS12 keystore.
keytool -genkeypair -noprompt \
    -storetype PKCS12 \
    -keystore "${WORK_DIR}/fdroid-repo.p12" \
    -storepass repopass -keypass repopass \
    -alias quark-fdroid-repo -keyalg RSA -keysize 2048 -validity 365 \
    -dname "CN=Quark F-Droid Repo Test, O=Autobutler, C=US" >/dev/null 2>&1
REPO_KS_B64="$(base64 < "${WORK_DIR}/fdroid-repo.p12" | tr -d '\n\r ')"
REPO_FP_RAW="$(keytool -list -v -keystore "${WORK_DIR}/fdroid-repo.p12" -storepass repopass -alias quark-fdroid-repo 2>/dev/null \
    | sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9A-Fa-f:]+).*/\1/p' | head -1 | tr -d ':' | tr '[:lower:]' '[:upper:]')"

FDROID_OUT2="${WORK_DIR}/fdroid-out2"
if PATH="${FDROID_STUB_BIN}:${PATH}" \
   FDROID_REPO_KEYSTORE_BASE64="${REPO_KS_B64}" \
   FDROID_REPO_KEYSTORE_PASSWORD="repopass" \
   FDROID_REPO_KEY_ALIAS="quark-fdroid-repo" \
   FDROID_REPO_KEY_PASSWORD="repopass" \
   "${FDROID_SCRIPT}" \
       --apk-dir "${OUT1}" \
       --version v0.36.0 \
       --out-dir "${FDROID_OUT2}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --local-only >"${WORK_DIR}/t16.out" 2>"${WORK_DIR}/t16.err"; then
    jar2_fp="$(keytool -printcert -jarfile "${FDROID_OUT2}/repo/index-v1.jar" 2>/dev/null \
        | sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9A-Fa-f:]+).*/\1/p' | head -1 | tr -d ':' | tr '[:lower:]' '[:upper:]')"
    apk2_fp="$(keytool -printcert -jarfile "${FDROID_OUT2}/repo/quark-v0.36.0-universal.apk" 2>/dev/null \
        | sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9A-Fa-f:]+).*/\1/p' | head -1)"
    if [[ "${jar2_fp}" == "${REPO_FP_RAW}" && "${apk2_fp}" == "${GOOD_FP}" ]]; then
        pass "android-publish-fdroid-repo --local-only signs index with provided keystore while APK keeps Play cert"
    else
        fail "fdroid --local-only provided keystore" "expected jar=${REPO_FP_RAW} apk=${GOOD_FP}, got jar=${jar2_fp} apk=${apk2_fp}"
    fi
else
    fail "fdroid --local-only provided keystore" "$(cat "${WORK_DIR}/t16.err" 2>/dev/null || echo 'script failed')"
fi

# Test 17: Missing APK fails cleanly before running fdroid.
mkdir -p "${WORK_DIR}/empty-apks"
FDROID_OUT3="${WORK_DIR}/fdroid-out3"
if PATH="${FDROID_STUB_BIN}:${PATH}" \
   "${FDROID_SCRIPT}" \
       --apk-dir "${WORK_DIR}/empty-apks" \
       --version 0.36.0 \
       --out-dir "${FDROID_OUT3}" \
       --local-only >/dev/null 2>"${WORK_DIR}/t17.err"; then
    fail "fdroid missing APK" "expected failure when Play-signed APK is missing"
else
    if grep -q "no Play-signed universal APK found" "${WORK_DIR}/t17.err" \
       && [[ ! -e "${FDROID_OUT3}/repo/index-v1.jar" ]]; then
        pass "android-publish-fdroid-repo fails cleanly when Play-signed APK is missing"
    else
        fail "fdroid missing APK" "unexpected stderr or index written: $(cat "${WORK_DIR}/t17.err")"
    fi
fi

# Test 18: Upload-key / mismatched-certificate APK is rejected before indexing.
FDROID_OUT4="${WORK_DIR}/fdroid-out4"
if PATH="${FDROID_STUB_BIN}:${PATH}" \
   "${FDROID_SCRIPT}" \
       --apk "${WORK_DIR}/wrong.apk" \
       --version 0.36.0 \
       --out-dir "${FDROID_OUT4}" \
       --expected-cert-sha256 "${GOOD_FP}" \
       --local-only >/dev/null 2>"${WORK_DIR}/t18.err"; then
    fail "fdroid wrong APK cert" "expected failure on mismatched APK certificate"
else
    if grep -q "does not match expected Play deployment certificate" "${WORK_DIR}/t18.err" \
       && [[ ! -e "${FDROID_OUT4}/repo/index-v1.jar" ]]; then
        pass "android-publish-fdroid-repo rejects upload-key / mismatched APK before building index"
    else
        fail "fdroid wrong APK cert" "unexpected stderr: $(cat "${WORK_DIR}/t18.err")"
    fi
fi

# Test 19: Non-local publish uploads APKs/icons before index-v2.json and index-v1.jar / entry.jar (Spaces + Azure).
UPLOAD_LOG="${WORK_DIR}/fdroid-uploads.log"
: > "${UPLOAD_LOG}"
FDROID_OUT5="${WORK_DIR}/fdroid-out5"
if PATH="${FDROID_STUB_BIN}:${PATH}" \
   FDROID_TEST_UPLOAD_LOG="${UPLOAD_LOG}" \
   FDROID_REPO_KEYSTORE_BASE64="${REPO_KS_B64}" \
   FDROID_REPO_KEYSTORE_PASSWORD="repopass" \
   FDROID_REPO_KEY_ALIAS="quark-fdroid-repo" \
   FDROID_REPO_KEY_PASSWORD="repopass" \
   SPACES_ACCESS_KEY_ID="spaces-key" \
   SPACES_SECRET_ACCESS_KEY="spaces-secret" \
   AZURE_STORAGE_SAS_TOKEN="sv=2022-11-02&sig=stub" \
   "${FDROID_SCRIPT}" \
       --apk "${OUT1}/quark-v0.36.0-universal.apk" \
       --version 0.36.0 \
       --out-dir "${FDROID_OUT5}" \
       --expected-cert-sha256 "${GOOD_FP}" >/dev/null 2>"${WORK_DIR}/t19.err"; then
    if python3 - "${UPLOAD_LOG}" <<'PY'
import sys

lines = [ln.strip() for ln in open(sys.argv[1], encoding="utf-8") if ln.strip()]
aws_lines = [ln for ln in lines if ln.startswith("aws ")]
az_lines = [ln for ln in lines if ln.startswith("az ")]

assert aws_lines, f"no aws calls logged: {lines}"
assert not any("--delete" in ln for ln in aws_lines), f"unexpected --delete in aws calls: {aws_lines}"
aws_assets = next((i for i, ln in enumerate(aws_lines) if "s3 sync" in ln and "s3://autobutler-quark-releases/fdroid/repo/" in ln), -1)
aws_v2 = next((i for i, ln in enumerate(aws_lines) if ln.endswith("/index-v2.json") or "/index-v2.json " in ln), -1)
aws_v1 = next((i for i, ln in enumerate(aws_lines) if ln.endswith("/index-v1.jar") or "/index-v1.jar " in ln), -1)
aws_entry = next((i for i, ln in enumerate(aws_lines) if ln.endswith("/entry.jar") or "/entry.jar " in ln), -1)
assert 0 <= aws_assets < aws_v2 < aws_v1, f"aws ordering wrong: {aws_lines}"
assert aws_v2 < aws_entry, f"aws entry.jar uploaded before index-v2.json: {aws_lines}"

assert len(az_lines) == 3, f"expected 3 staged az upload-batch calls (assets, index data, signed jars), got: {az_lines}"
assert all("dest=fdroid/repo " in ln for ln in az_lines), f"unexpected az dest: {az_lines}"
assert "icons/icon.png" in az_lines[0] and "quark-v0.36.0-universal.apk" in az_lines[0], f"missing assets in phase 1: {az_lines[0]}"
assert "index" not in az_lines[0] and "entry" not in az_lines[0], f"index leaked into phase 1: {az_lines[0]}"
assert "index-v2.json" in az_lines[1] and ".jar" not in az_lines[1], f"unexpected phase 2a: {az_lines[1]}"
assert "entry.jar" in az_lines[2] and "index-v1.jar" in az_lines[2], f"unexpected phase 2b: {az_lines[2]}"
PY
    then
        pass "android-publish-fdroid-repo uploads APKs/icons before index-v2.json and signed JAR indexes to Spaces and Azure"
    else
        fail "fdroid upload order" "unexpected upload log: $(cat "${UPLOAD_LOG}")"
    fi
else
    fail "fdroid upload order" "$(cat "${WORK_DIR}/t19.err" 2>/dev/null || echo 'script failed')"
fi

# Test 20: Workflow YAML and documentation assertions for self-hosted F-Droid repository (#6053).
if python3 - "${REPO_ROOT}/.github/workflows/release-android.yml" "${REPO_ROOT}/.github/workflows/release.yml" "${REPO_ROOT}/README.md" "${REPO_ROOT}/docs/android-release.md" <<'PY'
import re
import sys

rel_android_path, rel_path, readme_path, doc_path = sys.argv[1:5]
rel_android = open(rel_android_path, encoding="utf-8").read()
rel = open(rel_path, encoding="utf-8").read()
readme = open(readme_path, encoding="utf-8").read()
doc = open(doc_path, encoding="utf-8").read()

m_job = re.search(r"(?ms)^  publish-fdroid-repo:\n(.*?)(?=^  [a-zA-Z0-9_-]+:|\Z)", rel_android)
assert m_job, "missing publish-fdroid-repo job in release-android.yml"
job_block = m_job.group(1)
assert re.search(r"^\s*needs:\s*attach-android-apk\s*$", job_block, re.M), "publish-fdroid-repo must need attach-android-apk"
assert "(inputs.upload || inputs.distribute_only) && inputs.release_tag != '' && vars.FDROID_REPO_ENABLED == 'true'" in job_block, "missing FDROID_REPO_ENABLED guard"
assert "runs-on: ubuntu-latest" in job_block, "publish-fdroid-repo must run on ubuntu-latest"
assert "fdroidserver" in job_block, "publish-fdroid-repo must install fdroidserver"
assert "name: android-play-universal-apk" in job_block, "publish-fdroid-repo must download android-play-universal-apk"
assert "make publish/frontend/android/fdroid" in job_block, "publish-fdroid-repo must run make publish/frontend/android/fdroid"

m_secrets = re.search(r"(?ms)^    secrets:\n(.*?)(?=^defaults:|^jobs:)", rel_android)
assert m_secrets, "missing workflow_call.secrets block"
secrets_block = m_secrets.group(1)
for opt_secret in (
    "FDROID_REPO_KEYSTORE_BASE64",
    "FDROID_REPO_KEYSTORE_PASSWORD",
    "FDROID_REPO_KEY_ALIAS",
    "FDROID_REPO_KEY_PASSWORD",
    "SPACES_ACCESS_KEY_ID",
    "SPACES_SECRET_ACCESS_KEY",
    "AZURE_STORAGE_SAS_TOKEN",
):
    assert re.search(rf"^\s*{opt_secret}:\s*\n\s*required:\s*false\s*$", secrets_block, re.M), f"{opt_secret} must be optional (required: false)"

m_caller = re.search(r"(?ms)^  release-android:\n(.*?)(?=^  [a-zA-Z0-9_-]+:|\Z)", rel)
assert m_caller and "secrets: inherit" in m_caller.group(1), "release.yml release-android job must pass secrets: inherit"

for name, content in (("README.md", readme), ("docs/android-release.md", doc)):
    assert "https://quark.releases.autobutler.org/fdroid/repo" in content, f"{name} missing F-Droid repo HTTPS URL"
    assert "fdroidrepos://quark.releases.autobutler.org/fdroid/repo?fingerprint=" in content, f"{name} missing fdroidrepos:// fingerprint link"

for token in (
    "FDROID_REPO_KEYSTORE_BASE64",
    "FDROID_REPO_KEYSTORE_PASSWORD",
    "FDROID_REPO_KEY_ALIAS",
    "FDROID_REPO_KEY_PASSWORD",
    "FDROID_REPO_ENABLED",
):
    assert token in doc, f"docs/android-release.md missing {token}"
PY
then
    pass "release-android.yml, release.yml, README.md, and docs/android-release.md wire F-Droid repo publishing"
else
    fail "F-Droid workflow/docs assertions" "missing workflow guard, optional secrets, or F-Droid repo documentation"
fi

# Test 21: check-android-page-size.bash accepts 16 KB AABs/APKs (ignoring 32-bit armeabi-v7a) and rejects 4 KB ELF or misaligned STORED APK entries.
python3 - "${WORK_DIR}" <<'PY'
import os
import struct
import sys
import zipfile

work_dir = sys.argv[1]

def elf64(p_align: int, p_offset: int = 0, virtual_addr: int = 0) -> bytes:
    e_ident = b"\x7fELF" + bytes([2, 1, 1]) + (b"\x00" * 9)
    hdr = struct.pack("<2HI3QI6H", 3, 183, 1, 0, 64, 0, 0, 64, 56, 1, 0, 0, 0)
    prog_header = struct.pack("<2I6Q", 1, 5, p_offset, virtual_addr, virtual_addr, 120, 120, p_align)
    return e_ident + hdr + prog_header

def elf32(p_align: int = 0x1000) -> bytes:
    e_ident = b"\x7fELF" + bytes([1, 1, 1]) + (b"\x00" * 9)
    hdr = struct.pack("<2H5I6H", 3, 40, 1, 0, 52, 0, 0, 52, 32, 1, 0, 0, 0)
    prog_header = struct.pack("<8I", 1, 0, 0, 0, 84, 84, 5, p_align)
    return e_ident + hdr + prog_header

# Valid AAB with 64-bit 0x4000 libs and a 32-bit 0x1000 armeabi-v7a lib.
with zipfile.ZipFile(os.path.join(work_dir, "page-ok.aab"), "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("base/lib/arm64-v8a/libtsnetbridge.so", elf64(0x4000))
    zf.writestr("base/lib/x86_64/libtsnetbridge.so", elf64(0x10000))
    zf.writestr("base/lib/armeabi-v7a/libtsnetbridge.so", elf32(0x1000))

# Invalid AAB with incongruent p_offset / virtual_addr modulo 16 KB.
with zipfile.ZipFile(os.path.join(work_dir, "page-incongruent.aab"), "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("base/lib/arm64-v8a/libtsnetbridge.so", elf64(0x4000, p_offset=0x1000, virtual_addr=0x2000))

# Valid STORED APK where the uncompressed 64-bit .so data starts on a 16 KB boundary.
def write_stored_apk(path: str, align_16k: bool) -> None:
    name = b"lib/arm64-v8a/libtsnetbridge.so"
    payload = elf64(0x4000)
    header_without_extra = 30 + len(name)
    if align_16k:
        pad = (0x4000 - (header_without_extra % 0x4000)) % 0x4000
    else:
        pad = 7
    extra = b"\x00" * pad
    import zlib
    crc = zlib.crc32(payload) & 0xFFFFFFFF
    lfh = struct.pack(
        "<4s5H3I2H",
        b"PK\x03\x04", 20, 0, 0, 0, 0, crc, len(payload), len(payload), len(name), len(extra),
    ) + name + extra
    cd_offset = len(lfh) + len(payload)
    central_header = struct.pack(
        "<4s6H3I5H2I",
        b"PK\x01\x02", 20, 20, 0, 0, 0, 0, crc, len(payload), len(payload),
        len(name), 0, 0, 0, 0, 0, 0,
    ) + name
    eocd = struct.pack("<4s4H2IH", b"PK\x05\x06", 0, 0, 1, 1, len(central_header), cd_offset, 0)
    with open(path, "wb") as fp:
        fp.write(lfh + payload + central_header + eocd)

write_stored_apk(os.path.join(work_dir, "page-aligned.apk"), align_16k=True)
write_stored_apk(os.path.join(work_dir, "page-unaligned.apk"), align_16k=False)
PY

if "${PAGE_SIZE_SCRIPT}" "${WORK_DIR}/page-ok.aab" >/dev/null 2>"${WORK_DIR}/t21a.err" \
   && "${PAGE_SIZE_SCRIPT}" "${WORK_DIR}/page-aligned.apk" >/dev/null 2>>"${WORK_DIR}/t21a.err"; then
    pass "check-android-page-size accepts 16 KB-aligned AABs and STORED APKs"
else
    fail "check-android-page-size positive" "$(cat "${WORK_DIR}/t21a.err")"
fi

if ! "${PAGE_SIZE_SCRIPT}" "${WORK_DIR}/bad-4kb.aab" >/dev/null 2>"${WORK_DIR}/t21b.err" \
   && grep -q "p_align=0x1000" "${WORK_DIR}/t21b.err" \
   && ! "${PAGE_SIZE_SCRIPT}" "${WORK_DIR}/page-incongruent.aab" >/dev/null 2>"${WORK_DIR}/t21c.err" \
   && grep -q "not congruent modulo 16 KB" "${WORK_DIR}/t21c.err" \
   && ! "${PAGE_SIZE_SCRIPT}" "${WORK_DIR}/page-unaligned.apk" >/dev/null 2>"${WORK_DIR}/t21d.err" \
   && grep -q "uncompressed APK entry offset" "${WORK_DIR}/t21d.err" \
   && ! "${PAGE_SIZE_SCRIPT}" "${WORK_DIR}/unsigned.apk" >/dev/null 2>"${WORK_DIR}/t21e.err" \
   && grep -q "no 64-bit ELF shared libraries" "${WORK_DIR}/t21e.err"; then
    pass "check-android-page-size rejects 4 KB ELF alignment, incongruent offsets, unaligned STORED APKs, and archives missing 64-bit .so"
else
    fail "check-android-page-size negative" "one or more negative checks did not fail as expected"
fi

# Test 22: android-publish.bash rejects a 4 KB-aligned AAB before opening an edit.
publish 1 "failed the 16 KB memory page size check" "" \
    "android-publish refuses a 4 KB-aligned AAB before contacting Google Play" \
    --aab "${WORK_DIR}/bad-4kb.aab" --track internal

# Test 23: ci-android-ndk.bash exports Flutter's pinned NDK to GITHUB_ENV and release-android.yml runs it before building.
NDK_FAKE_SDK="${WORK_DIR}/fake-sdk"
mkdir -p "${NDK_FAKE_SDK}/cmdline-tools/latest/bin"
cat > "${NDK_FAKE_SDK}/cmdline-tools/latest/bin/sdkmanager" <<'EOF'
#! /usr/bin/env bash
set -euo pipefail
sdk_root=""
pkg=""
for arg in "$@"; do
    case "${arg}" in
        --sdk_root=*) sdk_root="${arg#--sdk_root=}" ;;
        ndk\;*) pkg="${arg#ndk;}" ;;
    esac
done
mkdir -p "${sdk_root}/ndk/${pkg}"
echo "Pkg.Revision = ${pkg}" > "${sdk_root}/ndk/${pkg}/source.properties"
EOF
chmod +x "${NDK_FAKE_SDK}/cmdline-tools/latest/bin/sdkmanager"

GH_ENV_1="${WORK_DIR}/github_env_1"
GH_ENV_2="${WORK_DIR}/github_env_2"
if GITHUB_ENV="${GH_ENV_1}" "${CI_NDK_SCRIPT}" "${NDK_FAKE_SDK}" "${NDK_FAKE_SDK}/cmdline-tools/latest/bin/sdkmanager" "28.2.13676358" \
   && GITHUB_ENV="${GH_ENV_2}" "${CI_NDK_SCRIPT}" "${NDK_FAKE_SDK}" "${NDK_FAKE_SDK}/cmdline-tools/latest/bin/sdkmanager" "28.2.13676358" \
   && grep -qx "ANDROID_NDK_HOME=${NDK_FAKE_SDK}/ndk/28.2.13676358" "${GH_ENV_1}" \
   && grep -qx "ANDROID_NDK_HOME=${NDK_FAKE_SDK}/ndk/28.2.13676358" "${GH_ENV_2}" \
   && python3 - "${REPO_ROOT}/.github/workflows/release-android.yml" <<'PY'
import sys
content = open(sys.argv[1], encoding="utf-8").read()
ndk_idx = content.find("scripts/ci-android-ndk.bash")
build_idx = content.find("make build/frontend/android/aab")
assert 0 <= ndk_idx < build_idx, "release-android.yml must run scripts/ci-android-ndk.bash before building AAB"
PY
then
    pass "ci-android-ndk.bash exports ANDROID_NDK_HOME via GITHUB_ENV and runs before release-android builds"
else
    fail "ci-android-ndk GITHUB_ENV and workflow wiring" "ANDROID_NDK_HOME export or release-android.yml step missing"
fi

if [[ "${failures}" -ne 0 ]]; then
    echo "test-android-distribution: ${failures} failed" >&2
    exit 1
fi

echo "test-android-distribution: all passed"

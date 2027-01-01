#! /usr/bin/env bash

# Shared Google Play Developer API v3 and APK certificate helpers for Android
# release scripts.
#
# Provides service-account RS256 JWT authentication (without gcloud or fastlane),
# applicationId discovery from android/app/build.gradle.kts, APK signing
# certificate SHA-256 verification, and HTTP request helpers that surface
# Google's error messages.
#
# Sourced by scripts/android-publish.bash, scripts/android-download-play-apk.bash,
# and scripts/android-publish-fdroid-repo.bash.
# cspell:words apksigner jarfile printcert

PLAY_DEFAULT_API="${GOOGLE_PLAY_API_BASE:-https://androidpublisher.googleapis.com/androidpublisher/v3}"
PLAY_DEFAULT_UPLOAD_API="${GOOGLE_PLAY_UPLOAD_API_BASE:-https://androidpublisher.googleapis.com/upload/androidpublisher/v3}"
PLAY_DEFAULT_TOKEN_URL="https://oauth2.googleapis.com/token"
PLAY_SCOPE="https://www.googleapis.com/auth/androidpublisher"
PLAY_DEFAULT_KEY="${HOME}/.config/quark/play-service-account.json"

# Google Play App Signing deployment certificate SHA-256 fingerprint for Quark
# (Play Console > Test and release > Setup > App signing > deployment_cert.der).
# Direct-distribution APKs must match this fingerprint so Play and Obtainium
# installs remain on a single upgradeable signing lineage.
PLAY_DEPLOYMENT_CERT_SHA256="5B:5C:4F:37:61:62:3C:DF:D8:2E:74:A2:2B:80:7C:1E:D1:FB:CB:A6:A7:7C:AD:05:5B:AF:9D:DD:51:AB:37:4E"

PLAY_ACCESS_TOKEN=""
PLAY_HTTP_STATUS=""
PLAY_HTTP_BODY=""

play_die() {
    echo "Error: $1" >&2
    shift
    for line in "$@"; do echo "  ${line}" >&2; done
    exit 1
}

play_b64url() {
    openssl base64 -A | tr '+/' '-_' | tr -d '='
}

# Read the package name from the build file rather than hardcoding it, so the
# release scripts and Gradle can never disagree about which Play listing is targeted.
play_read_package_name() {
    local repo_root="$1"
    local package_name
    package_name="$(sed -n 's/^[[:space:]]*applicationId[[:space:]]*=[[:space:]]*"\([^"]*\)".*$/\1/p' \
        "${repo_root}/android/app/build.gradle.kts" | head -1)"
    [[ -n "${package_name}" ]] || play_die \
        "could not read applicationId from android/app/build.gradle.kts."
    printf '%s' "${package_name}"
}

# Exchanges the service account key for an OAuth2 access token and stores it in
# PLAY_ACCESS_TOKEN. Uses GOOGLE_PLAY_SERVICE_ACCOUNT_JSON if set, otherwise
# reads default_key (default: ~/.config/quark/play-service-account.json).
play_authenticate() {
    local work_dir="$1"
    local token_url="${2:-${GOOGLE_PLAY_TOKEN_URL:-${PLAY_DEFAULT_TOKEN_URL}}}"
    local default_key="${3:-${PLAY_DEFAULT_KEY}}"

    local sa_json="${work_dir}/service-account.json"
    if [[ -n "${GOOGLE_PLAY_SERVICE_ACCOUNT_JSON:-}" ]]; then
        printf '%s' "${GOOGLE_PLAY_SERVICE_ACCOUNT_JSON}" > "${sa_json}"
    else
        [[ -f "${default_key}" ]] || play_die \
            "no Google Play service account credentials found." \
            "Set GOOGLE_PLAY_SERVICE_ACCOUNT_JSON, or place the JSON at:" \
            "  ${default_key}" \
            "See docs/android-release.md for how to create it."
        cp "${default_key}" "${sa_json}"
    fi
    chmod 600 "${sa_json}"

    jq -e . "${sa_json}" >/dev/null 2>&1 || play_die \
        "the service account credentials are not valid JSON." \
        "Pass the whole downloaded key file, not just the private key."

    local client_email
    client_email="$(jq -r '.client_email // empty' "${sa_json}")"
    [[ -n "${client_email}" ]] || play_die \
        "the service account JSON has no 'client_email'." \
        "This is a service account key, not an OAuth client secret -- create one under" \
        "IAM & Admin > Service Accounts > Keys."

    local key_pem="${work_dir}/key.pem"
    jq -r '.private_key // empty' "${sa_json}" > "${key_pem}"
    chmod 600 "${key_pem}"
    [[ -s "${key_pem}" ]] || play_die "the service account JSON has no 'private_key'."

    local now header payload signing_input jwt
    now="$(date +%s)"
    header="$(jq -cn '{alg:"RS256", typ:"JWT"}' | play_b64url)"
    payload="$(jq -cn \
        --arg iss "${client_email}" --arg scope "${PLAY_SCOPE}" --arg aud "${token_url}" \
        --argjson iat "${now}" \
        '{iss:$iss, scope:$scope, aud:$aud, iat:$iat, exp:($iat + 3600)}' | play_b64url)"
    signing_input="${header}.${payload}"

    # RS256 is PKCS#1 v1.5 over SHA-256, which is exactly what `openssl dgst -sign`
    # emits for an RSA key -- no DER unwrapping, unlike the ECDSA signatures the
    # App Store API wants.
    if ! printf '%s' "${signing_input}" \
        | openssl dgst -sha256 -sign "${key_pem}" -binary > "${work_dir}/sig.bin" 2>"${work_dir}/sign.err"; then
        play_die "could not sign the JWT with the service account private key." \
            "$(sed 's/^/    /' "${work_dir}/sign.err")"
    fi
    jwt="${signing_input}.$(play_b64url < "${work_dir}/sig.bin")"

    local token_response
    token_response="$(curl -sS -X POST "${token_url}" \
        --data-urlencode 'grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer' \
        --data-urlencode "assertion=${jwt}")"
    PLAY_ACCESS_TOKEN="$(printf '%s' "${token_response}" | jq -r '.access_token // empty' 2>/dev/null || true)"
    if [[ -z "${PLAY_ACCESS_TOKEN}" ]]; then
        local err_msg
        err_msg="$(printf '%s' "${token_response}" | jq -r '"\(.error // "?"): \(.error_description // "")"' 2>/dev/null || printf '%s' "${token_response}")"
        play_die "Google rejected the service account credentials." \
            "${err_msg}" \
            "Check the system clock is correct, and that the Play Developer API is enabled" \
            "for the service account's Google Cloud project."
    fi
}

# Executes an authenticated Play API request and stores the HTTP status code in
# PLAY_HTTP_STATUS and the response body in PLAY_HTTP_BODY.
play_api_raw() {
    local method="$1" url="$2"; shift 2
    local response
    response="$(curl -sS -w $'\n%{http_code}' -X "${method}" \
        -H "Authorization: Bearer ${PLAY_ACCESS_TOKEN}" "$@" "${url}")"
    PLAY_HTTP_STATUS="$(printf '%s' "${response}" | tail -1)"
    PLAY_HTTP_BODY="$(printf '%s' "${response}" | sed '$d')"
}

# Formats a failed Play API response using Google's error.message when available.
play_report_api_error() {
    local status="$1" body="$2" what="$3" package_name="$4"
    local detail
    detail="$(printf '%s' "${body}" | jq -r '.error.message // empty' 2>/dev/null || true)"
    [[ -n "${detail}" ]] || detail="${body}"
    echo "Error: ${what} failed (HTTP ${status})." >&2
    echo "  ${detail}" >&2
    case "${status}" in
        401) echo "  The access token was rejected. Check the system clock." >&2 ;;
        403) echo "  The service account lacks permission on '${package_name}'." >&2
             echo "  Grant it 'Release manager' in Play Console > Users and permissions." >&2 ;;
        404) echo "  No app '${package_name}' in this Play account, or the API is not enabled." >&2
             echo "  The listing must exist and have had one manual upload before the API" >&2
             echo "  will accept bundles for it." >&2 ;;
    esac
}

# Every API response goes through here so a failure reports Google's own message rather
# than an empty jq result twenty lines later.
play_api() {
    local method="$1" url="$2" what="$3" package_name="$4"; shift 4
    play_api_raw "${method}" "${url}" "$@"
    if [[ "${PLAY_HTTP_STATUS}" != 2* ]]; then
        play_report_api_error "${PLAY_HTTP_STATUS}" "${PLAY_HTTP_BODY}" "${what}" "${package_name}"
        return 1
    fi
    printf '%s' "${PLAY_HTTP_BODY}"
}

play_normalize_sha256() {
    printf '%s' "$1" | tr -d ':[:space:]' | tr '[:lower:]' '[:upper:]'
}

play_format_sha256() {
    printf '%s' "$1" | sed 's/../&:/g; s/:$//'
}

play_find_apksigner() {
    if command -v apksigner >/dev/null 2>&1; then
        command -v apksigner
        return 0
    fi
    local sdk
    for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do
        if [[ -n "${sdk}" && -d "${sdk}/build-tools" ]]; then
            local found
            found="$(ls -1 "${sdk}"/build-tools/*/apksigner 2>/dev/null | sort | tail -1 || true)"
            if [[ -n "${found}" && -x "${found}" ]]; then
                printf '%s' "${found}"
                return 0
            fi
        fi
    done
    return 1
}

play_verify_apk_cert() {
    local apk_path="$1" expected_norm="$2" expected_display="$3" work_dir="$4" label="${5:-downloaded APK}"
    local cert_out="${work_dir}/cert-verify.txt"
    local tool_used=""
    local raw_digests=""
    local apksigner_bin=""

    if apksigner_bin="$(play_find_apksigner 2>/dev/null)"; then
        tool_used="apksigner"
        if ! "${apksigner_bin}" verify --print-certs "${apk_path}" >"${cert_out}" 2>&1; then
            play_die "apksigner verification failed for '${apk_path}'." \
                "$(sed 's/^/    /' "${cert_out}")"
        fi
        raw_digests="$(sed -nE 's/.*SHA-256 digest:[[:space:]]*([0-9a-fA-F:]+).*/\1/p' "${cert_out}")"
    elif command -v keytool >/dev/null 2>&1; then
        tool_used="keytool"
        if ! keytool -printcert -jarfile "${apk_path}" >"${cert_out}" 2>&1; then
            play_die "keytool failed to read signing certificate from '${apk_path}'." \
                "$(sed 's/^/    /' "${cert_out}")"
        fi
        if grep -qi 'Not a signed jar file' "${cert_out}"; then
            play_die "'${apk_path}' is not signed (keytool reported 'Not a signed jar file')."
        fi
        raw_digests="$(sed -nE 's/^[[:space:]]*SHA256:[[:space:]]*([0-9a-fA-F:]+).*/\1/p' "${cert_out}")"
    else
        echo "Warning: neither apksigner nor keytool is installed; skipping APK signing certificate verification." >&2
        return 0
    fi

    if [[ -z "${raw_digests}" ]]; then
        play_die "${tool_used} did not report any SHA-256 signing certificate fingerprint for '${apk_path}'." \
            "$(sed 's/^/    /' "${cert_out}")"
    fi

    local matched=0
    local found_formatted=""
    local digest norm fmt
    while IFS= read -r digest; do
        [[ -n "${digest}" ]] || continue
        norm="$(play_normalize_sha256 "${digest}")"
        fmt="$(play_format_sha256 "${norm}")"
        if [[ -n "${found_formatted}" ]]; then
            found_formatted="${found_formatted}, ${fmt}"
        else
            found_formatted="${fmt}"
        fi
        if [[ "${norm}" == "${expected_norm}" ]]; then
            matched=1
        fi
    done <<< "${raw_digests}"

    if [[ "${matched}" -ne 1 ]]; then
        play_die "${label} signing certificate does not match expected Play deployment certificate." \
            "Expected: ${expected_display}" \
            "Found:    ${found_formatted}" \
            "Refusing to write output: an upload-key or mismatched APK cannot upgrade Play installs."
    fi

    echo "Verified APK signing certificate via ${tool_used}: ${expected_display}" >&2
}

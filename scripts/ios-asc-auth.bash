#! /usr/bin/env bash

# Shared App Store Connect API helpers for the iOS release scripts: ES256 JWT
# authentication, bundle ID discovery from the Xcode project, and requests that surface
# Apple's error messages.
#
# Sourced by scripts/ios-next-build-number.bash and scripts/ios-testflight-notes.bash.

ASC_API="${APP_STORE_CONNECT_API_BASE:-https://api.appstoreconnect.apple.com/v1}"

ASC_JWT=""
ASC_HTTP_STATUS=""
ASC_HTTP_BODY=""

asc_die() {
    echo "Error: $1" >&2
    shift
    for line in "$@"; do echo "  ${line}" >&2; done
    exit 1
}

asc_check_setup() {
    local tool
    for tool in openssl curl jq xxd awk; do
        command -v "${tool}" >/dev/null 2>&1 || asc_die "'${tool}' is required but not installed."
    done

    if [[ -z "${APP_STORE_CONNECT_KEY_ID:-}" || -z "${APP_STORE_CONNECT_ISSUER_ID:-}" ]]; then
        asc_die "APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID must be set." \
            "See docs/ios-release.md for how to create the API key."
    fi
}

asc_read_bundle_id() {
    local repo_root="$1" bundle_id
    # The test target's identifier is the app's plus a suffix, so exclude it.
    bundle_id="$(grep -o 'PRODUCT_BUNDLE_IDENTIFIER = [^;]*;' \
        "${repo_root}/ios/Runner.xcodeproj/project.pbxproj" \
        | sed -E 's/PRODUCT_BUNDLE_IDENTIFIER = "?([^";]*)"?;/\1/' \
        | grep -v '\.RunnerTests$' | head -1)"
    [[ -n "${bundle_id}" ]] || asc_die "could not read PRODUCT_BUNDLE_IDENTIFIER from the Xcode project"
    printf '%s' "${bundle_id}"
}

asc_b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

asc_pad32() {
    # Left-pad to at least 64 hex characters, then keep the last 64, which also drops a
    # DER sign-padding byte. Padding comes first: "${1: -64}" is empty for a shorter
    # number, and a number that starts with a zero byte is shorter.
    local hex
    hex="$(printf '%064s' "$1" | tr ' ' '0')"
    printf '%s' "${hex: -64}"
}

# Signs a token and stores it in ASC_JWT. It is good for 15 minutes; call this again for
# anything that runs longer.
asc_authenticate() {
    local work_dir="$1"
    local key_path="${work_dir}/key.p8"
    if [[ -n "${APP_STORE_CONNECT_PRIVATE_KEY:-}" ]]; then
        printf '%s' "${APP_STORE_CONNECT_PRIVATE_KEY}" > "${key_path}"
    else
        local default_key="${HOME}/.appstoreconnect/private_keys/AuthKey_${APP_STORE_CONNECT_KEY_ID}.p8"
        [[ -f "${default_key}" ]] || asc_die \
            "no App Store Connect private key found." \
            "Set APP_STORE_CONNECT_PRIVATE_KEY, or place the .p8 at:" \
            "  ${default_key}"
        cp "${default_key}" "${key_path}"
    fi

    local now header payload signing_input
    now="$(date +%s)"
    # Apple rejects tokens with a lifetime over 20 minutes.
    header="$(jq -cn --arg kid "${APP_STORE_CONNECT_KEY_ID}" \
        '{alg:"ES256", kid:$kid, typ:"JWT"}' | asc_b64url)"
    payload="$(jq -cn --arg iss "${APP_STORE_CONNECT_ISSUER_ID}" --argjson iat "${now}" \
        '{iss:$iss, iat:$iat, exp:($iat + 900), aud:"appstoreconnect-v1"}' | asc_b64url)"
    signing_input="${header}.${payload}"

    if ! printf '%s' "${signing_input}" \
        | openssl dgst -sha256 -sign "${key_path}" -binary > "${work_dir}/sig.der" 2>"${work_dir}/sign.err"; then
        asc_die "could not sign the JWT with that private key." \
            "$(cat "${work_dir}/sign.err")" \
            "Is the key the full .p8, including the BEGIN/END lines?"
    fi

    # JWS wants the raw r||s pair, but openssl emits ASN.1 DER: SEQUENCE { INTEGER r,
    # INTEGER s }. Pull both integers out and left-pad each to 32 bytes.
    local ints r_hex s_hex
    ints="$(openssl asn1parse -inform DER -in "${work_dir}/sig.der" \
        | awk -F: '/INTEGER/ {gsub(/[ \t]/, "", $NF); print $NF}')"
    r_hex="$(printf '%s' "${ints}" | sed -n 1p)"
    s_hex="$(printf '%s' "${ints}" | sed -n 2p)"
    [[ -n "${r_hex}" && -n "${s_hex}" ]] || asc_die "could not parse the ECDSA signature."

    ASC_JWT="${signing_input}.$(printf '%s%s' "$(asc_pad32 "${r_hex}")" "$(asc_pad32 "${s_hex}")" \
        | xxd -r -p | asc_b64url)"
}

# Executes an authenticated request and stores the HTTP status code in ASC_HTTP_STATUS
# (000 when Apple could not be reached) and the response body in ASC_HTTP_BODY.
asc_api_raw() {
    local method="$1" url="$2"; shift 2
    local response
    response="$(curl -sS -w $'\n%{http_code}' -X "${method}" \
        -H "Authorization: Bearer ${ASC_JWT}" "$@" "${url}" || true)"
    ASC_HTTP_STATUS="$(printf '%s' "${response}" | tail -1)"
    ASC_HTTP_BODY="$(printf '%s' "${response}" | sed '$d')"
}

# Exits with Apple's own message for the last request.
asc_die_api_error() {
    local detail
    detail="$(printf '%s' "${ASC_HTTP_BODY}" \
        | jq -r '.errors[]? | "\(.title): \(.detail)"' 2>/dev/null || printf '%s' "${ASC_HTTP_BODY}")"
    if [[ "${ASC_HTTP_STATUS}" == "401" ]]; then
        asc_die "App Store Connect rejected the credentials (401)." "${detail}" \
            "Check APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID match the .p8."
    fi
    asc_die "App Store Connect returned ${ASC_HTTP_STATUS}." "${detail}"
}

asc_get() {
    asc_api_raw GET "$1"
    [[ "${ASC_HTTP_STATUS}" == "200" ]] || asc_die_api_error
    printf '%s' "${ASC_HTTP_BODY}"
}

asc_app_id() {
    local bundle_id="$1" app_id
    app_id="$(asc_get "${ASC_API}/apps?filter%5BbundleId%5D=${bundle_id}" | jq -r '.data[0].id // empty')" || exit 1
    [[ -n "${app_id}" ]] || asc_die \
        "no app in App Store Connect with bundle ID '${bundle_id}'." \
        "Register the bundle ID and create the app record first."
    printf '%s' "${app_id}"
}

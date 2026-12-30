#! /usr/bin/env bash
# cspell:words configtest netcheck netmap userspace

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/check-headscale-recipe.bash

Validates the self-hosted connection server in deploy/headscale (#5654): reads
the settings that must hold, runs each tool's own config check, then starts the
stack on a private Docker network with a local certificate and enrolls devices
through it. It publishes no port and removes everything it started.

Needs Docker with the Compose plugin, and jq.
USAGE
    exit 0
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RECIPE="${ROOT_DIR}/deploy/headscale"
DOMAIN=connect.example.org
TAILSCALE_IMAGE=tailscale/tailscale:v1.104.7
PROJECT="quark-connect-check-$$"

fail() {
    echo "check-headscale-recipe: $*" >&2
    exit 1
}

if ! docker compose version >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    fail "needs a running Docker with the Compose plugin. Start Docker Desktop, or see https://docs.docker.com/get-docker/"
fi

if ! command -v jq >/dev/null; then
    fail "needs jq. Install it with your package manager, such as 'brew install jq' or 'apt install jq'"
fi

# --- Settings a tool would accept either way ---------------------------------
require() {
    grep -Eq -- "$2" "${RECIPE}/$1" || fail "deploy/headscale/$1: $3"
}
require config.yaml '^    enabled: true$' "the embedded relay must be on (derp.server.enabled: true)"
require config.yaml '^    verify_clients: true$' "verify_clients must be true, or the relay is open to anyone"
require config.yaml '^    stun_listen_addr: 0\.0\.0\.0:3478$' "STUN must listen on UDP 3478"
require config.yaml '^  urls: \[\]$' "derp.urls must be empty, so no public relay is used"
for address in listen_addr metrics_listen_addr grpc_listen_addr; do
    require config.yaml "^${address}: 127\.0\.0\.1:" "${address} must stay on loopback"
done
if grep -rnE 'ts\.autobutler\.org|tailscale\.com|hskey-|[A-Z_]+_KEY=.*[0-9a-f]{16}' "${RECIPE}" --exclude=provisioning.env --exclude=README.md; then
    fail "deploy/headscale names a production host or holds a key (above)"
fi
# The systemd steps in the README install the same releases the Dockerfile does.
headscale_version="$(sed -n 's/^FROM headscale\/headscale:v//p' "${RECIPE}/Dockerfile")"
provisioning_version="$(sed -n 's/.*cmd\/provisioning@\(v[0-9.]*\)$/\1/p' "${RECIPE}/Dockerfile")"
require README.md "HEADSCALE_VERSION=${headscale_version//./\\.}\$" "HEADSCALE_VERSION must match the Dockerfile (${headscale_version})"
require README.md "cmd/provisioning@${provisioning_version//./\\.}\$" "the provisioning version must match the Dockerfile (${provisioning_version})"

# --- A copy to run, so nothing is written to the checkout --------------------
WORK="$(mktemp -d "${TMPDIR:-/tmp}/check-headscale-recipe.XXXXXX")"
compose() {
    docker compose --project-name "${PROJECT}" --project-directory "${WORK}" \
        -f "${WORK}/compose.yaml" -f "${WORK}/check.yaml" "$@"
}
cleanup() {
    local status=$?
    if [[ ${status} -ne 0 ]]; then
        compose logs --tail 40 >&2 || true
    fi
    compose down --volumes --remove-orphans --timeout 1 >/dev/null 2>&1 || true
    docker image rm "${PROJECT}" >/dev/null 2>&1 || true
    rm -rf "${WORK}"
}
trap cleanup EXIT

cp "${RECIPE}"/{compose.yaml,Dockerfile,config.yaml,policy.hujson,Caddyfile,quark-provisioning.service} "${WORK}/"
echo "PROVISIONING_HOUSEHOLD_KEY=$(openssl rand -hex 32)" >"${WORK}/provisioning.env"
# The network has no way out, so the certificate comes from Caddy's own authority.
sed "s/^${DOMAIN} {\$/&\n\ttls internal/" "${RECIPE}/Caddyfile" | awk '{ gsub(/\\n\\t/, "\n\t"); print }' >"${WORK}/Caddyfile.check"
grep -q 'tls internal' "${WORK}/Caddyfile.check" || fail "Caddyfile no longer has a '${DOMAIN} {' block"

device() {
    cat <<EOF
  $1:
    image: ${TAILSCALE_IMAGE}
    entrypoint: ["tailscaled", "--tun=userspace-networking", "--state=mem:", "--socket=/tmp/tailscaled.sock"]
    environment:
      SSL_CERT_FILE: /caddy/caddy/pki/authorities/local/root.crt
      TS_DEBUG_ALWAYS_USE_DERP: "true"
      TS_NO_LOGS_NO_SUPPORT: "true"
    volumes: ["caddy-data:/caddy:ro"]
    networks: [check]
EOF
}
{
    cat <<EOF
services:
  headscale:
    image: ${PROJECT}
    network_mode: !reset null
    networks: {check: {aliases: [${DOMAIN}]}}
  provisioning:
    image: ${PROJECT}
    network_mode: service:headscale
  caddy:
    network_mode: service:headscale
    volumes: ["./Caddyfile.check:/etc/caddy/Caddyfile:ro"]
EOF
    device quark
    device phone
    device neighbor
    echo 'networks: {check: {internal: true}}'
} >"${WORK}/check.yaml"

# --- Each tool's own check ---------------------------------------------------
echo "Checking the config files..."
docker compose -f "${WORK}/compose.yaml" config --quiet
compose build --quiet headscale
compose run --rm --no-deps -T headscale configtest
docker run --rm -v "${WORK}/Caddyfile:/etc/caddy/Caddyfile:ro" caddy:2 \
    caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 || fail "caddy validate rejects the Caddyfile"
if command -v systemd-analyze >/dev/null; then
    mkdir "${WORK}/units"
    sed 's|^ExecStart=.*|ExecStart=/bin/true|' "${WORK}/quark-provisioning.service" >"${WORK}/units/quark-provisioning.service"
    printf '[Service]\nExecStart=/bin/true\n' >"${WORK}/units/headscale.service"
    systemd-analyze verify --man=no "${WORK}/units/quark-provisioning.service"
else
    echo "Skipping the systemd unit: no systemd-analyze on this machine."
fi

# --- Enroll through the whole stack ------------------------------------------
echo "Starting the stack..."
compose up --detach --wait --quiet-pull headscale provisioning caddy quark phone neighbor

provision() {
    compose exec -T caddy wget -qO- --no-check-certificate \
        --header 'Content-Type: application/json' --post-data "$1" "https://${DOMAIN}/provision"
}
field() {
    sed -n "s/.*\"$2\":\"\([^\"]*\)\".*/\1/p" <<<"$1"
}
retry() {
    for _ in {1..15}; do
        "$@" && return 0
        sleep 1
    done
    return 1
}
ts() {
    local name="$1"
    shift
    compose exec -T "${name}" tailscale --socket=/tmp/tailscaled.sock "$@"
}
join() {
    ts "$1" up --login-server="https://${DOMAIN}" --authkey="$2" --hostname="$1" --accept-dns=false --timeout=30s ||
        fail "$1 could not join with the key /provision returned"
}

retry provision '{"device_id":"warm-up"}' >/dev/null 2>&1 || fail "/provision does not answer through Caddy"
first="$(provision '{"device_id":"quark"}')"
household="$(field "${first}" household)"
token="$(field "${first}" household_token)"
second="$(provision "{\"device_id\":\"phone\",\"household\":\"${household}\",\"household_token\":\"${token}\"}")"
other="$(provision '{"device_id":"neighbor"}')"
[[ "$(field "${second}" household)" == "${household}" ]] || fail "pairing did not keep the household"
if provision "{\"device_id\":\"intruder\",\"household\":\"${household}\",\"household_token\":\"wrong\"}" >/dev/null 2>&1; then
    fail "/provision accepted a wrong household token"
fi

join quark "$(field "${first}" auth_key)"
join phone "$(field "${second}" auth_key)"
join neighbor "$(field "${other}" auth_key)"

netcheck="$(ts phone netcheck 2>&1)"
grep -q 'UDP: true' <<<"${netcheck}" || fail "STUN on UDP 3478 did not answer: ${netcheck}"

quark_ip="$(ts quark ip -4)"
relayed() {
    ts phone ping --c 1 --until-direct=false "${quark_ip}" 2>&1 | grep 'via DERP(quark)'
}
retry relayed || fail "the phone cannot reach the Quark through the embedded relay"
neighbor_status="$(ts neighbor status)"
if grep -qF "${quark_ip}" <<<"${neighbor_status}"; then
    fail "a device in another household can see the Quark"
fi
# What Headscale made of policy.hujson, by IP protocol (6 is TCP, 17 is UDP): the web ports and the voice port (#5941).
open_ports="$(ts quark debug netmap | jq -c '[.PacketFilterRules[] | [.IPProto, ([.DstPorts[].Ports | [.First, .Last]] | unique)]] | sort')"
[[ "${open_ports}" == '[[[6],[[80,80],[443,443]]],[[17],[[41911,41911]]]]' ]] ||
    fail "the household reaches other ports than TCP 80 and 443 and UDP 41911: ${open_ports}"

echo "deploy/headscale works: enrolled, relayed through its own server, households apart."

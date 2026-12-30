<!-- cspell:ignore preauthkeys -->

# Run your own connection server

This directory sets up a replacement for `quark.ts.autobutler.org`: one small public server that lets phones reach a
Quark away from home. One server can carry many households, and none of them can see each other.
[Remote access without Autobutler](../../docs/remote-access-continuity.md) explains why you might want it and what a
Quark can do with it today. Read
[what works today](../../docs/remote-access-continuity.md#switching-to-another-connection-server) before you start.

It runs three programs:

| Program | What it does |
| --- | --- |
| [Headscale](https://github.com/juanfont/headscale) | Introduces devices to each other, and relays their encrypted traffic when they cannot connect directly |
| Provisioning (`cmd/provisioning`) | Gives each Quark its own household and hands out single-use keys at `/provision` |
| [Caddy](https://caddyserver.com) | Holds the HTTPS certificate and passes requests to the other two |

The relay is Headscale's embedded DERP server with STUN on UDP 3478. The configuration lists no public relays, so
nothing depends on Tailscale Inc.'s servers. `verify_clients: true` limits the relay to devices enrolled here.

## What you need

- A Linux server with a public IPv4 address, amd64 or arm64. 1 GB of memory is enough. A home connection behind a
  provider's shared address (CGNAT) does not work.
- A domain name whose DNS points at the server. These steps use `connect.example.org`.
- These ports open in the server's firewall and in the provider's:

| Port | Used for |
| --- | --- |
| TCP 80 | Getting the certificate, then redirecting to HTTPS |
| TCP 443 | Coordination, `/provision` and the relay |
| UDP 3478 | STUN, which helps devices connect directly |

## Set up with Docker Compose

Install [Docker Engine](https://docs.docker.com/engine/install/) on the server. Docker Desktop is not a substitute,
because the containers use the host's network.

```bash
git clone --depth 1 https://github.com/autobutler-org/quark.git
cd quark/deploy/headscale
sed -i 's/connect\.example\.org/YOUR.DOMAIN/g' config.yaml Caddyfile
(umask 077; echo "PROVISIONING_HOUSEHOLD_KEY=$(openssl rand -hex 32)" > provisioning.env)
docker compose up -d --build
```

Write `provisioning.env` once and keep it. [Backups](#back-it-up) says why.

## Set up with systemd

On Debian 13, Ubuntu 24.04 or newer, without Docker. Clone the repository and run the `sed` line above first, then install Go from
<https://go.dev/dl/> and run this from `quark/deploy/headscale`:

```bash
HEADSCALE_VERSION=0.29.9
curl -fLo /tmp/headscale.deb "https://github.com/juanfont/headscale/releases/download/v${HEADSCALE_VERSION}/headscale_${HEADSCALE_VERSION}_linux_$(dpkg --print-architecture).deb"
sudo apt install -y caddy /tmp/headscale.deb

GOBIN="$PWD/bin" go install github.com/autobutler-org/quark/cmd/provisioning@v0.70.0
sudo install -m 0755 bin/provisioning /usr/local/bin/provisioning

sudo install -m 0644 config.yaml policy.hujson /etc/headscale/
sudo install -m 0644 Caddyfile /etc/caddy/Caddyfile
sudo install -m 0644 quark-provisioning.service /etc/systemd/system/
echo "PROVISIONING_HOUSEHOLD_KEY=$(openssl rand -hex 32)" | sudo install -m 0600 /dev/stdin /etc/headscale/provisioning.env

sudo systemctl daemon-reload
sudo systemctl enable headscale quark-provisioning caddy
sudo systemctl restart headscale quark-provisioning caddy
```

## Check it

```bash
curl https://connect.example.org/health
curl -X POST https://connect.example.org/provision -H 'Content-Type: application/json' -d '{"device_id":"test"}'
```

The first prints a passing status. The second returns `auth_key`, `household` and `household_token`, and it creates a
real, empty household. Remove that household afterward. With Compose, put `docker compose exec` in front of each
`headscale` command; with systemd, use `sudo`.

```bash
headscale users list
headscale users destroy --identifier ID
```

A new household is limited to five requests an hour from one address, so do not repeat the test in a loop.

## Connect a Quark

On the home Wi-Fi, an admin opens Settings › Network, taps **Switch connection service** and enters
`https://connect.example.org`. Quark expects the provisioning service at `/provision` on the same address, which is where
this recipe puts it. It works for a Quark that already uses another server, and phones move over the next time they open
Quark at home.

To let people scan a QR code with their phone's camera instead, make one that holds this link:

```text
quark://app/settings/network?connect=https://connect.example.org
```

You can also set both variables in the environment of `quark serve` and restart it. They win over Settings, which then
can't change the server:

```text
QUARK_HEADSCALE_URL=https://connect.example.org
QUARK_PROVISIONING_URL=https://connect.example.org/provision
```

`policy.hujson` lets a device reach its own household on TCP ports 80 and 443 and, for the sound of voice rooms, UDP
port 41911 only. If your Quark's web server listens on another port, such as 8080 in a container, add it there and
restart Headscale. Voice rooms work away from home only on UDP 41911. If your copy of `policy.hujson` is from before
voice rooms, add `"udp:41911"` to it.

## Back it up

Three things belong together. Losing any of them means every Quark and phone has to enroll again.

| What | Compose | systemd |
| --- | --- | --- |
| Database and server keys | volume `quark-connect_headscale-data` | `/var/lib/headscale` |
| Household key | `provisioning.env` | `/etc/headscale/provisioning.env` |
| Your domain name | your registrar | your registrar |

Stop Headscale while you copy its database. Changing the household key invalidates every household token.

## What the operator can see

The operator sees which devices are enrolled, their addresses, when they connect and how much they relay. The traffic
stays encrypted between the phone and the Quark. An operator could still add a device of their own to a household and
reach its Quark's sign-in page, so use a server run by someone you trust.
[#5655](https://github.com/autobutler-org/quark/issues/5655) tracks pinning the Quark's certificate inside the tunnel,
so the app notices if a server stands in for the Quark.

## Change the recipe

`make check/headscale-recipe` validates these files, then starts the whole stack in Docker, enrolls devices and sends
traffic through the relay. CI runs it when anything here changes. The versions in the `Dockerfile` and in the systemd
steps have to match, and the check fails when they do not.

The provisioning source is
[`cmd/provisioning` at v0.70.0](https://github.com/autobutler-org/quark/tree/v0.70.0/cmd/provisioning), under this
repository's license. Autobutler's own copy has since moved to its infrastructure repository.

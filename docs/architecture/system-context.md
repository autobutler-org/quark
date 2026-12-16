# System context

Quark runs as a single process on a device in the user's home — typically an ARM board running NixOS (built
from `flake.nix` and `nix/`), or a Mac. There is no cloud component: clients talk straight to the device.

```mermaid
flowchart TB
    user((User))

    subgraph clients["Clients"]
        browser["Browser<br/>Flutter web"]
        phone["iOS / Android app<br/>Flutter"]
    end

    subgraph device["Quark device"]
        direction TB
        svc["quark serve<br/>(systemd unit / launchd)"]
        public["Embedded web build<br/>internal/server/public"]
        tsnet["tsnet node<br/>pkg/util/remoteutil"]
        dbs[("SQLite<br/>quark.db")]
        data[("Data dir<br/>files/")]
        usb[("Managed USB drives<br/>auto-mounted")]
    end

    tailnet(["Tailscale tailnet"])
    github(["GitHub Releases<br/>self-update"])
    provision(["Auth-key provisioning<br/>service"])

    user --> browser & phone
    browser -- "HTTPS :443 (self-signed, TLS 1.3)<br/>or HTTP :8080 in dev" --> svc
    phone -- "HTTPS + WebSocket" --> svc
    phone -. "away from home" .-> tailnet
    tailnet -. "reverse proxy" .-> tsnet --> svc
    svc --> public
    svc --> dbs
    svc --> data
    svc --> usb
    svc -. "check / download update" .-> github
    tsnet -. "first-time auth key" .-> provision
```

## Processes and entry points

`cmd/quark/main.go` is a cobra CLI with four commands:

| Command         | What it does                                                                        |
| --------------- | ----------------------------------------------------------------------------------- |
| `quark install` | writes the service unit (`internal/install`) and places the binary for the service user |
| `quark serve`   | builds `deputil.DefaultDependencies()` and calls `server.StartServer`                 |
| `quark version` | prints the build version                                                            |
| `quark auth-key` | derives the auth key a script signs in with, from a Quark's salt and a prompted password ([auth.md](../auth.md)) |

On NixOS appliances (`nix/modules/appliance.nix`), `quark serve` runs directly under a declarative systemd
unit without `apt`. On legacy Debian/Ubuntu hosts with `apt`, `quark install --system-only` runs as root
before every service start so its setup reaches devices already in the field; it also calls
`pkg/util/aptutil`, writing `/etc/apt/apt.conf.d/52quark-unattended-upgrades` to limit unattended-upgrades to
Debian's security pocket without auto-rebooting (#2122), installing that package in the background if missing,
and holding installed kernel/bootloader packages with `apt-mark hold` (#2124, releasable via
`sudo quark install --release-kernel-hold` / `/etc/quark/release-kernel-hold`). Legacy Armbian images were
retired in favor of NixOS (`flake.nix`, `nix/`). Without `apt` (NixOS, macOS, minimal containers), the `apt`
step is skipped with a log line.

`quark serve` binds `HTTPS_PORT` (default 443) with a self-signed certificate from `tlsutil`, or `PORT` (default
8080) in insecure dev mode. The same listener serves the API under `/api/v0`, Swagger under `/swagger`, and the
Flutter web build for every other path (an SPA fallback returns `index.html` so go_router can read the URL).

## Storage devices

Quark treats storage as a set of *managed devices*: the internal data directory plus any USB drive it has
adopted. `storageutil.StorageService` owns the list; a monitor goroutine polls every five seconds, auto-mounts
new drives. Every file path a client sees is scoped to a device serial,
which is also the key of the access table.

## Remote access

Remote access is opt-in from Settings. When on, `remoteutil` starts an embedded Tailscale node (`tsnet`) that
reverse-proxies to the local listener, so the phone reaches the device over the tailnet without port forwarding.
The node's state persists; an auth key is provisioned only when there is none. Because the proxy connects from
loopback, `X-Forwarded-For` is trusted only from loopback (or `QUARK_TRUSTED_PROXIES`), which keeps the login
rate limiter keyed on the real client IP.
Before it builds a node, `remoteutil` and the phone bridge (`packages/tailnet_flutter/cmd/tsnetbridge`) turn off the diagnostic log and
client-metrics upload that library otherwise sends to its vendor, for the life of the process (#3786). Release
builds and both phone builds also compile that uploader out (`ts_omit_logtail`). Relay use is unchanged.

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
        tailscaled["tailscaled<br/>(host daemon)"]
        dbs[("PostgreSQL")]
        data[("Data dir<br/>files/")]
        usb[("Managed USB drives<br/>auto-mounted")]
    end

    tailnet(["Tailnet<br/>(WireGuard)"])
    control(["Connection service<br/>Autobutler's, another Headscale,<br/>or the household's own tailnet"])
    github(["GitHub Releases<br/>self-update"])
    provision(["Auth-key provisioning<br/>service"])

    user --> browser & phone
    browser -- "HTTPS :443 (self-signed, TLS 1.3)<br/>or HTTP :8080 in dev" --> svc
    phone -- "HTTPS + WebSocket" --> svc
    phone -. "away from home" .-> tailnet
    tailnet -. "UDP 41641" .-> tailscaled -- "HTTPS to the same listener" --> svc
    svc -. "LocalAPI Unix socket<br/>internal/settings/remote.go" .-> tailscaled
    tailscaled -. "register, fetch peers" .-> control
    svc --> public
    svc --> dbs
    svc --> data
    svc --> usb
    svc -. "check / download update" .-> github
    svc -. "auth keys" .-> provision
```

## Processes and entry points

`cmd/quark/main.go` is a cobra CLI. These are its main commands:

| Command         | What it does                                                                        |
| --------------- | ----------------------------------------------------------------------------------- |
| `quark serve`   | builds `deputil.DefaultDependencies()` and calls `server.StartServer`                 |
| `quark version` | prints the build version                                                            |
| `quark auth-key` | derives the auth key a script signs in with, from a Quark's salt and a prompted password ([auth.md](../auth.md)) |

`doctor`, `bundle`, `openapi` and `movetopostgres` are the others; `quark --help` lists them all.

On NixOS appliances (`nix/modules/appliance.nix`), `quark serve` runs directly under a declarative systemd
unit, and the system, kernel included, updates through the signed OTA update (`nix/modules/ota.nix`). The
other supported host is a container ([container.md](../container.md)). #4683 removed `quark install` and the
Debian/Ubuntu `apt` setup it ran as root before every service start; Armbian images were retired in favor of
NixOS before that.

`quark serve` binds `HTTPS_PORT` (default 443) with a self-signed certificate from `tlsutil`, or `PORT` (default
8080) in insecure dev mode. The same listener serves the API under `/api/v1`, Swagger under `/swagger`, and the
Flutter web build for every other path (an SPA fallback returns `index.html` so go_router can read the URL).

## Storage devices

Quark treats storage as a set of *managed devices*: the internal data directory plus any USB drive it has
adopted. `storageutil.StorageService` owns the list; a monitor goroutine polls every five seconds, auto-mounts
new drives. Every file path a client sees is scoped to a device serial,
which is also the key of the access table.

## Remote access

Remote access is opt-in from Settings. The Quark runs no tailnet node of its own: `settings.Manager`
(`internal/settings/remote.go`) drives the host's `tailscaled` daemon over its LocalAPI Unix socket,
`/run/tailscale/tailscaled.sock` or `QUARK_TAILSCALE_SOCKET` (`internal/settings/localapi.go`). It sets the control URL
and the hostname, starts and logs out the node, and reads its status. The appliance runs the daemon from
`services.tailscale` in `nix/modules/appliance.nix`; a container mounts the host's socket
([container.md](../container.md#remote-access-tailscale)). Multi-instance mode leaves remote access off.

`tailscaled` delivers tailnet traffic straight to the server's own listener, so no reverse proxy sits in between and no
port has to be forwarded. The phone reaches `https://<tailnet IP>:<port>`, and TLS runs inside the tunnel. The login
rate limiter sees the phone's tailnet address. `X-Forwarded-For` is trusted only from loopback, or from
`QUARK_TRUSTED_PROXIES` when it is set.

The iOS, Android and Linux apps run an embedded `tsnet` node, the bridge in
`packages/tailnet_flutter/cmd/tsnetbridge`, which refuses any certificate but the one the app pinned at home. On a
household's own tailnet the app can use the device's Tailscale connection instead.

An admin picks the connection service in Settings › Network: Autobutler's, another Headscale server, or the household's
own tailnet. The choice is stored in the `settings` table and `tailscaled` keeps the node's keys, so a restart reuses
them. The Quark asks the provisioning service for an auth key when an admin turns remote access on, when `tailscaled`
has no usable login, and once for each phone that pairs. A service without provisioning uses an admin's key or sign-in.
[Remote access without Autobutler](../remote-access-continuity.md) covers switching.

Neither side sends the networking library's diagnostic log to its vendor (#3786). The appliance sets
`disableUpstreamLogging` on `tailscaled`. The bridge turns the log and client metrics off for the life of the process,
and app builds also compile the uploader out (`ts_omit_logtail`).

# Quark as a NixOS service

`services.quark` runs Quark as one more service on a NixOS machine that already does other things, usually behind
the nginx or Caddy it already has. A machine that only runs Quark uses the appliance image instead
(`nixosModules.quark-appliance`, [`nix/modules/appliance.nix`](../nix/modules/appliance.nix)), which also takes over
the hostname, SSH, Avahi, Tailscale and the firewall. Both define `quark.service`, so a host enables one of them.

The module is [`nix/modules/service.nix`](../nix/modules/service.nix). Each release ships it in `quark-nix.tar.gz`
and on the `nix-release` branch as `nixosModules.default`, where its package is that release's binary:

```nix
{
  inputs.quark.url = "github:autobutler-org/quark/nix-release";

  outputs = { nixpkgs, quark, ... }: {
    nixosConfigurations.homeserver = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        quark.nixosModules.default
        { services.quark.enable = true; }
        ./configuration.nix
      ];
    };
  };
}
```

`nix flake update quark` and a rebuild move to the newest release. The data stays in `/var/lib/quark` and the
database.

## What it sets up

- The `quark` user and group, and `/var/lib/quark`. The server keeps its data in `/var/lib/quark/data`, or in
  `dataDir`.
- `quark.service`, with `restic`, `exiftool` and the PostgreSQL client tools on its `PATH` and `libheif` on its
  library path. The unit can write only to `/var/lib/quark` and `dataDir`, and has no capabilities, unless `port` is below 1024.
- A `quark` database and role in the host's `services.postgresql`, reached over the Unix socket. The host's other
  databases, its PostgreSQL package and its settings are left alone.

It does not touch the hostname, SSH, the firewall, Avahi, Tailscale, zram or `os-release`.

## What the app leaves out

The machine is not Quark's to manage, so the module sets `QUARK_SHARED_HOST=true` and the settings that belong to
the appliance are not offered:

- **SSH access** and the **device name** are gone from Settings > Network.
- **Storage** lists the filesystem that holds `/var/lib/quark` and says Quark does not manage the computer's drives.
  There is nothing to mount, eject or give a role, and no camera card import. The off-site backup stays.
- **Bluetooth speakers** are not offered.

Their endpoints answer like `GET /api/v1/admin/restart`: `available: false` with the reason `shared_host`, and a
change is refused with 409 before anything on the machine is touched. `GET /api/v1/storage/devices/status` carries
the same pair as `hardware`.

**Restart** stays, because it works here: Quark exits and `Restart=always` starts it again. It never reboots the
computer, and `GET /api/v1/admin/restart` says so with `restarts: quark`. Updates were
already read-only, since a rebuild installs them. Casting, remote access and TLS are untouched, which is why this
is not `--multi-instance`: that mode is for several instances behind a load balancer and turns those off too.

`QUARK_SHARED_HOST` is read by `quark serve` anywhere, not only under the module.

## Options

All under `services.quark`.

| Option | Default | Purpose |
| --- | --- | --- |
| `enable` | `false` | Run Quark |
| `package` | the flake's `quark` | The server to run. From a release's flake, that release's binary |
| `port` | `8080` | TCP port the web server binds |
| `listenAddress` | `127.0.0.1` | `QUARK_LISTEN_ADDRESS`: the one IP address the web server binds. `0.0.0.0` or `::` is every interface, over IPv4 and IPv6 |
| `castPort` | `41910` | `QUARK_CAST_PORT`: the port for casting to a TV, TCP and UDP |
| `voicePort` | `41911` | `QUARK_VOICE_PORT`: the UDP port for the sound of chat's voice rooms |
| `voiceAddress` | `null` | `QUARK_VOICE_ADDRESS`: the public IPv4 address or hostname where people outside reach `voicePort`, for a server behind a router or NAT ([Voice rooms](container.md#voice-rooms-at-a-public-web-address)) |
| `dataDir` | `/var/lib/quark/data` | `QUARK_DATA_DIR`: where the files, keys and working state live, for example on a second disk. Changing it does not move the old data. `quark bundle` run by hand needs it as `--data-dir` |
| `tls.enable` | `false` | Serve HTTPS directly on `port` instead of plain HTTP for a proxy |
| `tls.certificate`, `tls.key` | `null` | PEM files to serve, readable by the `quark` user. Unset, Quark makes a self-signed pair |
| `trustedProxies` | `[ ]` (loopback) | `QUARK_TRUSTED_PROXIES`: the proxies whose `X-Forwarded-*` headers Quark believes |
| `openFirewall` | `false` | Open `port`, `castPort` (TCP and UDP) for casting to a TV, and `voicePort` (UDP) for voice rooms |
| `database.createLocally` | `true` | Create the database and role in the host's `services.postgresql` |
| `database.host` | `/run/postgresql` | Socket directory, host name or address |
| `database.port` | the host's `services.postgresql.settings.port` | |
| `database.name` | `quark` | |
| `database.user` | `quark` | |
| `database.package` | the host's `services.postgresql.package` | Where `pg_dump`, `pg_restore` and `psql` come from. At least as new as the server |
| `environmentFile` | `null` | Secrets kept out of the Nix store: `PGPASSWORD`, or a whole `QUARK_DATABASE_URL`, which overrides `database.*` |

Quark binds `port` on `listenAddress` only, which is loopback unless you change it. For another machine to reach
it directly, set `listenAddress` to an address that machine can reach, or to `0.0.0.0`, and set `openFirewall`.

Casting does not follow `listenAddress`, because the TV is on the home network: while something is cast, Quark
listens on `castPort` on every interface. With `openFirewall` off, the NixOS firewall keeps other machines away from
it, and casting does not work. A host with the firewall disabled should not rely on that.

Voice rooms do not follow `listenAddress` either: from the first time somebody joins one, LiveKit listens on
`voicePort` on every interface. With `openFirewall` off, people see "Can't reach voice on this Quark" and everything
else works.

LiveKit comes from the nixpkgs your host is built on, and Quark needs 1.14.1 or later. On an older one, voice rooms are
unavailable until you update nixpkgs.

A mistake is reported when the system is built, naming the option to change: `createLocally` with a `host` or
`port` that is another server, `createLocally` with a `name` and `user` that differ, a certificate without its key,
or a PostgreSQL older than 14.

## Behind nginx

Quark serves plain HTTP on `127.0.0.1:8080` and nginx terminates TLS. Uploads are large and the event stream must
not be buffered:

```nix
services.nginx.virtualHosts."cloud.example.org" = {
  forceSSL = true;
  enableACME = true;
  locations."/" = {
    proxyPass = "http://127.0.0.1:${toString config.services.quark.port}";
    proxyWebsockets = true;
    recommendedProxySettings = true;
    extraConfig = ''
      client_max_body_size 0;
      proxy_request_buffering off;
      proxy_buffering off;
      proxy_read_timeout 1h;
    '';
  };
};
```

`recommendedProxySettings` sends `X-Forwarded-For` and `X-Forwarded-Proto`, which Quark believes from loopback. For
a proxy on another machine, list it in `trustedProxies`, set `listenAddress` to an address it can reach and set
`openFirewall`. See
[Behind a proxy](container.md#behind-a-proxy).

## Another PostgreSQL server

Point Quark at a server it does not manage, here a second one on port 5433. Create the role and the database there
first. The server needs PostgreSQL 14 or newer with the `pg_trgm` and `unaccent` extensions installed; the database's
owner can create both.

```nix
services.quark = {
  enable = true;
  port = 8090;
  database = {
    createLocally = false;
    host = "127.0.0.1";
    port = 5433;
    name = "family_cloud";
    user = "family_cloud";
  };
  environmentFile = "/run/secrets/quark.env";
};
```

`/run/secrets/quark.env` holds `PGPASSWORD=...`, written by whatever manages the host's secrets. Backup and restore
use the same server, port, database and password.

## What it does not do yet

- **Set up remote access.** The module does not run `tailscaled`, so turning remote access on in the app fails
  unless the host runs it and lets the `quark` user reach its socket.
- **Run two copies.** The user name and data directory are fixed.

## Checks

`nix/checks/service-eval.nix` evaluates the module on a host with its own hostname, SSH and PostgreSQL and checks
that none of them change. `nix/checks/service-vm.nix` boots two hosts: one with the defaults behind nginx beside
another virtual host and database, bound to loopback only, and one that uses a second PostgreSQL server with a
password from a file and answers the first host over the network. On the first it creates the owner account and
signs in through nginx, checks that SSH, the hostname, Bluetooth and drive management answer `shared_host` and that
a rename is refused, restarts Quark from the API without rebooting the host, and loads the web app: its page, the scripts that start it, and
the same page for a route only the app knows. It fetches them with `curl`; no browser runs the app.

Flutter does not build inside Nix here, so the web app comes from outside: `make build/frontend/web`, then

```bash
QUARK_WEB_PUBLIC="$PWD/internal/server/public" nix build --impure .#checks.x86_64-linux.service-vm
```

Without `QUARK_WEB_PUBLIC` the check builds Quark with no web app and skips that last part. CI always passes one,
built by the `nixos-web` job of `nixos-check.yml`.

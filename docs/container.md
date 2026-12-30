# Running Quark in a Container

Every release publishes a multi-architecture image to GHCR:

```text
ghcr.io/autobutler-org/quark:0.36.2
ghcr.io/autobutler-org/quark:latest
```

It carries a released binary and its runtime dependencies — no Go toolchain and no source.
`linux/amd64` and `linux/arm64` are both in the manifest, so the same tag runs on a cloud VM and on
a Raspberry Pi.

The image bundles `postgresql-client-19` (`pg_dump`, `pg_restore`, and `psql`, supporting
PostgreSQL 14–19), `restic`, `dcraw`, `libimage-exiftool-perl`, `livekit-server`, and `libheif1` with its `libde265`
decoder plugin, which decodes HEIC photos (#4202). It carries no `ffmpeg` and no HEVC encoder (#2378). A video's thumbnail is a keyframe decoded in pure Go for AV1 and VP8
(or rendered by the client for other codecs), and probing, trimming, and converting video copy
streams in pure Go. A RAW photo's preview is decoded from the embedded JPEG in pure Go (#4198),
falling back to `dcraw` or `exiftool` when needed. Quark requires a PostgreSQL database configured
via `QUARK_DATABASE_URL`.

To build it yourself for the host architecture, run `make build/docker`. It packages the most recent
git tag; pass `BUILD_NAME=X.Y.Z` for a different released version. The image cannot be built for a
version that was never released — there is no build stage, only a download of that release's assets.

## Locally

From a checkout of this repository, start the local development PostgreSQL container first and then
run Quark against it:

```bash
make serve/postgres
make serve/docker
```

That runs PostgreSQL (`compose.yaml`) and the most recent tagged Quark image on
<http://localhost:8080>, connecting over the `quark_default` Docker network with `QUARK_DATABASE_URL`
and keeping files and runtime state in a named `quark-data` volume so the account you create on
first launch survives a restart. Ctrl-C stops the Quark container; `make clean/docker` clears a
container left behind by a crashed run and leaves both the volume and PostgreSQL alone. Override with
`DOCKER_PORT=`, `BUILD_NAME=`, `DOCKER_IMAGE=` or `DOCKER_VOLUME=`; `docker volume rm quark-data`
starts the volume over, and `make clean/postgres/data` resets the local PostgreSQL database. Port
8080 is the one `make serve/backend` uses too, so pass `DOCKER_PORT=9000` to run both at once.

Without a checkout, start PostgreSQL first (or point `QUARK_DATABASE_URL` at an existing server) and
run Quark directly:

```bash
docker run -d --name quark --restart unless-stopped -p 8080:8080 \
  -e QUARK_RESTART_SUPERVISED=1 \
  -e QUARK_DATABASE_URL='postgres://quark:password@db.example:5432/quark?sslmode=require' \
  -v quark-data:/var/lib/quark ghcr.io/autobutler-org/quark:latest
```

Structured metadata lives in PostgreSQL, while uploaded files and TLS state live under
`/var/lib/quark`, so the container itself stays disposable.

The entrypoint is `quark` with a default command of `serve`, so any other subcommand is reachable
the usual way:

```bash
docker run --rm ghcr.io/autobutler-org/quark:latest version
```

## Running your own build

The image compiles nothing, but it will run a working-tree binary bind-mounted over the one it
ships:

```bash
GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -o build/quark-linux ./cmd/quark/main.go
docker run --rm \
  -e QUARK_DATABASE_URL='postgres://quark:quark@postgres:5432/quark?sslmode=disable' \
  -v "$PWD/build/quark-linux:/usr/local/bin/quark:ro" \
  ghcr.io/autobutler-org/quark:0.36.2 version
```

Use it to check a change under the shipped runtime — same base image, same backup and RAW tools, same
`quark` user, same mount layout — or to test `arm64` from an `amd64` machine and the other way
around. It is not a development loop; `make watch/backend` still is.

`GOARCH` has to match the platform Docker runs the image as (`arm64` on Apple Silicon, `amd64`
otherwise), or the binary will not exec. The mount is `:ro` on purpose: nothing in the container has
any business writing to its own executable.

The web frontend is `//go:embed`ed into the binary, so the UI you get is whatever was in
`internal/server/public/` at build time — run `make build/frontend/web` first, or a stale UI ships
with your fresh backend.

This runs a released image with an unreleased binary. If your working tree carries a database
migration the release does not, it runs against your configured PostgreSQL database and does not roll
back. A binary without that migration then refuses to start against that database: the container
exits, and its log reports the schema version mismatch.

## Updating

Update containerized deployments by pulling a newer image tag and recreating the container (or
updating the Deployment image in Kubernetes):

```bash
docker pull ghcr.io/autobutler-org/quark:latest
docker rm -f quark
docker run -d --name quark --restart unless-stopped -p 8080:8080 \
  -e QUARK_RESTART_SUPERVISED=1 \
  -e QUARK_DATABASE_URL='postgres://quark:password@db.example:5432/quark?sslmode=require' \
  -v quark-data:/var/lib/quark ghcr.io/autobutler-org/quark:latest
```

Quark no longer downloads or replaces binaries inside the container; all application updates arrive
through the container image.

**Restart** in Settings exits the Quark process so its supervisor can start it again. The image
cannot inspect the container's restart policy, so the button stays hidden unless you tell Quark one
exists: set `QUARK_RESTART_SUPERVISED=1` alongside `--restart unless-stopped` (or `always`), or in
the Kubernetes Deployment's `env`. Without a restart policy, leave it unset so the button does not
stop Quark permanently.

## Kubernetes

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: quark-data
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 100Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: quark
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: quark
  template:
    metadata:
      labels:
        app: quark
    spec:
      containers:
        - name: quark
          image: ghcr.io/autobutler-org/quark:latest
          ports:
            - containerPort: 8080
          env:
            # PostgreSQL connection URL stored in a Kubernetes Secret (`quark-db` / `url`).
            - name: QUARK_DATABASE_URL
              valueFrom:
                secretKeyRef:
                  name: quark-db
                  key: url
            # Every request arrives from the ingress controller, so Quark has to
            # believe its X-Forwarded-For to rate-limit logins per client rather
            # than per ingress pod. Set this to the CIDR your ingress pods run
            # in (often the cluster's pod CIDR), and keep loopback if you also
            # forward traffic from a local reverse proxy; see "Behind a proxy" below.
            - name: QUARK_TRUSTED_PROXIES
              value: "10.244.0.0/16,127.0.0.1,::1"
            # The Deployment starts Quark again when it exits, so Settings can
            # offer Restart; see "Updating" above.
            - name: QUARK_RESTART_SUPERVISED
              value: "1"
          volumeMounts:
            - name: data
              mountPath: /var/lib/quark
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: quark-data
---
apiVersion: v1
kind: Service
metadata:
  name: quark
spec:
  selector:
    app: quark
  ports:
    - port: 80
      targetPort: 8080
```

One replica and `strategy: Recreate` are required: the file store lives on a `ReadWriteOnce`
volume, and the event bus and background job queue belong to a single process. Running multiple
instances against one shared database is tracked in #2964.

## PostgreSQL

Quark runs exclusively on PostgreSQL (#4609) and requires `QUARK_DATABASE_URL` to start:

```bash
docker run -d --name quark --restart unless-stopped -p 8080:8080 \
  -e QUARK_RESTART_SUPERVISED=1 \
  -e QUARK_DATABASE_URL='postgres://quark:password@db.example:5432/quark?sslmode=require' \
  -v quark-data:/var/lib/quark ghcr.io/autobutler-org/quark:latest
```

In Kubernetes, store the URL in a `Secret` and pass it via `QUARK_DATABASE_URL`.

- **The database starts empty.** Quark runs its migrations on first start and applies new ones on
  upgrades. It refuses to start on a database that already holds tables it did not create: give it
  a dedicated database, or a dedicated schema with `?search_path=<schema>` on the URL.
- **Quark never resets or repairs a PostgreSQL database.** If it cannot connect, or finds a schema
  it cannot carry forward, it exits with a message describing what it found and what to do.
- **The `/var/lib/quark` volume is still required.** Uploaded files, generated TLS certificates, and
  working state live under `/var/lib/quark`.

### Requirements

- **PostgreSQL 14 or newer.** Development (`compose.yaml`) and CI run PostgreSQL 19. An older
  server is refused at startup with the version it reported.
- **`pg_trgm` extension support.** Migrations enable `pg_trgm` for filename search; the database
  role needs permission to create extensions, or a database administrator should enable `pg_trgm`
  ahead of time.
- **`fsync` and `synchronous_commit` not `off`.** Quark refuses to start if either setting is
  disabled, because a crash could lose or corrupt committed writes
  ([Durability](architecture/durability.md#postgresql)).

### Connection settings

`QUARK_DATABASE_URL` accepts a PostgreSQL connection URL,
`postgres://<user>:<password>@<host>:<port>/<database>?<options>`:

- Use `sslmode=require` (or `verify-full`) when connecting over a network; use `sslmode=disable`
  only on a private loopback/container network.
- Use `search_path=<schema>` to isolate Quark in its own schema inside a shared database.
- Quark's connection pool opens up to 16 connections, returns idle connections after 5 minutes, and
  retires connections after 30 minutes so a failover or DNS change takes effect without a restart.
  Leave headroom for those connections under the server's `max_connections` (plus `pg_dump` runs).
- Sessions are pinned to UTC regardless of the server or role time zone default.

### Backup and restore

The container image includes `restic`, `pg_dump`, `pg_restore`, and `psql`. Snapshot backups copy
data drives alongside a custom-format `pg_dump` into an encrypted `restic` repository under
`backups/restic` ([Backup](architecture/backup.md)).

To back up or restore manually:

1. Dump the database, or rely on your managed PostgreSQL backups:

   ```bash
   pg_dump --format=custom --file=quark.dump "$QUARK_DATABASE_URL"
   ```

   `pg_dump` and `pg_restore` do not accept `search_path` in a connection URL. If
   `QUARK_DATABASE_URL` sets `search_path`, strip it from the URL passed to `pg_dump`/`pg_restore`
   and pass `--schema=<schema>` instead.

2. Back up the uploaded files under `/var/lib/quark/data/files/` (or take a Quark snapshot backup
   via `restic`).

To restore manually:

1. Stop Quark.
2. Create an empty database and restore the dump:

   ```bash
   pg_restore --no-owner --dbname="$QUARK_DATABASE_URL" quark.dump
   ```

3. Restore your files under `/var/lib/quark/data/files/`.
4. Start Quark. Startup reads `quark_migrations` and applies any newer migrations. A dump from a
   newer schema version than the container is served as it is, without migrating.

To move a whole install between deployments using a single archive, use `quark bundle export` and
`quark bundle import` ([Moving a whole Quark to a new install](architecture/bundle.md)). A legacy
SQLite database (`quark.db`) in the data directory is moved into an empty PostgreSQL database when
Quark starts, or by hand with `quark move-to-postgres`
([Moving to PostgreSQL](architecture/postgres-move.md)).

## The data directory

The mount point is `/var/lib/quark`, the whole `quark` home directory rather than just `data/`
inside it. It contains `data/` (uploaded files and self-signed TLS certificates) alongside `.cache/`
and user configuration under `$HOME`.

Pointing it at a host directory instead of a named volume:

```bash
make serve/docker DOCKER_DATA=/absolute/path/to/quark
```

The path must be absolute and must already exist. Docker treats a relative source path as a named
volume rather than a bind mount, so the Makefile target rejects relative paths up front.

An empty directory is fine; the server creates `data/` inside it on first boot. Pointing a container
at an **existing** Quark directory means the container reads and writes your real files alongside
the configured PostgreSQL database.

### Choosing another directory

`QUARK_DATA_DIR`, or `quark serve --data-dir`, names the data directory itself, the one that holds `files/`. It must
be an absolute path, on storage that outlives the container, and either empty or already a Quark's: the server
refuses to start on a directory that holds other things. Do not put it on a USB drive that Quark manages.

```bash
docker run -e QUARK_DATA_DIR=/data -v /srv/quark:/data ...
```

Nothing is moved when it changes. Stop Quark and move the old directory's contents first.

When several instances share one data directory, `QUARK_STATE_DIR` (or `--state-dir`) gives each a directory of its own
for what belongs to that host: the self-signed certificate (`certs/`) and the thumbnail, comic and lyrics caches
(`cache/`). All of it is made again when missing, so it can be a scratch volume. Unset, it is the data directory.

### Why the user is named `quark`

The name is load-bearing. `storageutil.GetDataDir()`
([`pkg/util/storageutil/dir.go`](../pkg/util/storageutil/dir.go)) resolves to `/var/lib/quark/data`
only when the process user is literally `quark`; under any other user name it falls back to
`$HOME/quark/data`. Overriding the container user (a `runAsUser` in Kubernetes or `docker run -u`)
moves state outside `/var/lib/quark` unless `QUARK_DATA_DIR` names a directory inside that mount.

To fix host bind-mount permission errors (`EACCES`), chown the directory to uid/gid 999 instead of
overriding `--user`:

```bash
sudo chown -R 999:999 /absolute/path/to/quark
```

On Docker Desktop for macOS, virtiofs maps ownership automatically so bind mounts work without
changing ownership.

## Remote access (Tailscale)

Quark no longer runs an embedded `tsnet` node inside the server process. Instead, it talks to a
`tailscaled` daemon over its LocalAPI Unix socket (`/run/tailscale/tailscaled.sock` by default, or
`QUARK_TAILSCALE_SOCKET` if mounted at another path).

In containerized deployments, you can either publish Quark through a sidecar/host `tailscaled`
reverse proxy or bind-mount the host daemon's Unix socket into the container:

```bash
docker run -d --name quark --restart unless-stopped -p 8080:8080 \
  -e QUARK_RESTART_SUPERVISED=1 \
  -e QUARK_DATABASE_URL='postgres://quark:password@db.example:5432/quark?sslmode=require' \
  -e QUARK_TAILSCALE_SOCKET=/run/tailscale/tailscaled.sock \
  -v /run/tailscale/tailscaled.sock:/run/tailscale/tailscaled.sock \
  -v quark-data:/var/lib/quark ghcr.io/autobutler-org/quark:latest
```

Ensure the host `tailscaled` daemon grants access to the container user (for example by running
`tailscaled` with socket permissions/operator configuration allowing container uid `999`, or via
`tailscale set --operator=...` on Linux hosts where the user exists). Leave the socket unmounted if
remote access is terminated outside Quark.

The daemon, not Quark, owns the UDP port that phones reach directly: 41641 by default. With the host's
daemon there is nothing to publish from the Quark container; allow UDP 41641 through the host firewall.
A sidecar daemon on bridge networking needs the port published (`-p 41641:41641/udp` on the sidecar), or
phones fall back to a relay. If the home router offers no UPnP, NAT-PMP or PCP, forward UDP 41641 to the
host.

## Storage and external drives

Host USB drive discovery and mounting now use `udisks2` over the system D-Bus (built for
systemd/NixOS appliance hosts rather than containers running `sudo mount`). The container image
does not bundle `sudo`, add `quark` to the `disk` group, or configure `/etc/sudoers.d/quark`.

In containers, attach extra host storage without `--privileged` by bind-mounting additional
directories directly under `/var/lib/quark` or alongside your deployment storage layout.

## Multi-instance mode

When running multiple Quark instances behind a load balancer or Kubernetes Ingress against one shared
PostgreSQL database and shared files store (#2964, #2969), enable multi-instance mode with a single switch:

```bash
QUARK_MULTI_INSTANCE=true
```

or pass `--multi-instance` to `quark serve`.

Give each instance a name of its own with `QUARK_INSTANCE_ID` (letters, digits, `-`, `_` and `.`), for example
the pod name through the Kubernetes downward API. It names the instance's scratch directory under
`data/tmp/`, leads the owner value in the `jobs` table, and is logged at startup, so a job row can be traced to
the instance that ran it. Two running instances must never share one: the second
refuses to start. Left unset, each start picks a random id.

Run **one Quark instance per container or host** so port bindings and the Go memory limit do not
conflict. That limit is 60% of the container's memory limit (`--memory`), or of the host's RAM when that is
smaller or the container has no limit. Set `GOMEMLIMIT` to choose it yourself.

In multi-instance mode:

- **Load-balancer TLS termination (#3086):** Quark serves plain HTTP on `$PORT` (default `8080`), never
  generates or rewrites self-signed certificates under `<dataDir>/certs/`, and refuses startup if
  `--tls-cert`/`QUARK_TLS_CERT` or `--tls-key`/`QUARK_TLS_KEY` are also set. Terminate TLS at the
  load balancer or ingress controller and set `QUARK_TRUSTED_PROXIES` to the proxy CIDR.
- **PostgreSQL only:** `QUARK_DATABASE_URL` must be a valid PostgreSQL connection URL. Legacy SQLite
  auto-migration (`quark.db`) is skipped so replicas never inspect or rewrite SQLite files on a shared volume.
- **Remote access disabled:** Quark does not connect to `tailscaled` or enroll a household node at boot.
  Status and diagnostics report `available: false` (`reason: "multi_instance"`), and enable, disable,
  device-pairing, and path routes return `409 Conflict`. Route external access through your load balancer.
- **Updates managed by the image:** `GET /api/v1/version` reports `multiInstance: true` and
  `updatesDisabled: true` so the UI explains that updates arrive by deploying a newer container image.
- **Hardware storage disabled:** Quark does not start the USB hotplug monitor, does not probe `udisks2`
  or `<dataDir>/mounts/`, exposes only the configured shared files root, and returns `409 Conflict` for
  USB mount/unmount, drive-role changes, and camera-card import routes.
- **Host-level controls disabled:** SSH access management, hostname renaming (and Avahi D-Bus queries),
  and single-instance restart report `available: false` (`reason: "multi_instance"`) and return
  `409 Conflict` on mutations. Containers do not advertise `_quark._tcp` via Avahi.
- **Casting to a TV disabled:** `GET /api/v1/cast/targets` lists none and `POST /api/v1/cast` returns `409 Conflict`,
  since a cast runs in one process on the home network.
- **Voice rooms disabled:** `GET /api/v1/chat/rooms` reports `available: false`, the apps show no voice button, and
  joining returns `409 Conflict`. Who is in a room lives in one process, so two people who reached different instances
  would never hear each other. If only one instance serves at a time, see [Voice rooms](#voice-rooms).

## Casting to a TV

Quark finds TVs by multicast, which does not cross a Docker bridge network, so a container on one shows no **Cast**
button. Run it with `--network host` to cast. The TV then reaches it on TCP port 41910 and answers its search on UDP port
41910; open both to the home network on a host with a firewall. `QUARK_CAST_PORT` moves both to another port.

## Voice rooms

The image carries `livekit-server`, which Quark starts the first time somebody joins a voice room in chat. The sound
goes over UDP port 41911, apart from the web port. Without it people see "Can't reach voice on this Quark", and
everything else works.

- **With `--network host`**, which is the simplest way, there is nothing to publish. Open UDP 41911 to the home network
  on a host with a firewall.
- **On a bridge network**, publish it with `-p 41911:41911/udp`, with the same number on both sides. LiveKit tells the
  apps to send sound to the container's own address, such as `172.17.0.3`, so publishing alone reaches it from
  the Docker host but not from other devices. For those, set `QUARK_VOICE_ADDRESS` to the Docker host's address on the
  home network, such as `192.168.1.20`, or use `--network host`.

`QUARK_VOICE_PORT` moves it to another port. Voice rooms then work at home only, because the app's connection from away
carries UDP 41911 and no other port.

### Voice rooms at a public web address

Whether to open the port to the internet depends on how people reach your Quark:

- **At home, or away through remote access:** forward nothing.
- **At a public web address, on a server with its own public IP address:** open UDP 41911 in its firewall.
- **At a public web address, behind a router or NAT:** forward UDP 41911 on the router to the Quark, with the same
  number on both sides, and set `QUARK_VOICE_ADDRESS` to the public address. A web proxy such as Caddy carries only
  the web port, not this one.

`QUARK_VOICE_ADDRESS` is one IPv4 address or a hostname, such as `quark.example.com`, without `https://` or a port. Quark
offers it to callers beside the addresses it has itself, so people at home still connect directly.

- **A hostname suits an address that changes.** Quark looks it up when somebody joins and nobody else is in a voice
  room, and restarts LiveKit if the address is new. While people are in a room it keeps the old address, so someone
  outside may have to wait until the room is empty.
- **The name has to lead to the public address from the Quark itself.** If it leads to the Quark's own address or to
  loopback, because of the router's DNS or a line in `/etc/hosts`, Quark logs that it is not offering
  `QUARK_VOICE_ADDRESS`, and voice works at home only. NixOS adds such a line for the machine's own full host name. Use
  another name for the same address, or the IP address.
- **It holds one address.** A container on a bridge network that people use both at home and at a public web address
  needs `--network host`, unless the router lets devices at home use the public address.

In multi-instance mode voice rooms are off. If you use that mode only so an update can start the new version before the
old one stops, and one instance serves the rest of the time, set `QUARK_VOICE_SINGLE_SERVING=true` on every instance to
turn them on.

- **Never set it when a load balancer spreads requests over several instances.** People in the same room could be on
  different instances, where they neither see nor hear each other.
- During an update, a call drops when the old instance stops, and the apps join again on the new one. If both run on one
  host, joining on the new instance fails until the old one has stopped, because the old one still holds the voice port.

## TLS

The image sets `QUARK_INSECURE=true`, so it serves plain HTTP on `$PORT` (8080). This is the right
default for a container: in a cluster TLS terminates at the ingress, and on a cloud runtime it
terminates at the load balancer, so a self-signed certificate inside the pod is something to work
around rather than a protection. In multi-instance deployments, set `QUARK_MULTI_INSTANCE=true` (or
`--multi-instance`), which also serves plain HTTP for load-balancer TLS termination and disables all
single-host features (and rejects `--tls-cert`/`--tls-key`).

Do not expose port 8080 directly to the internet. To use Quark's own self-signed certificate
instead, unset `QUARK_INSECURE` and set `HTTPS_PORT`.

To serve a certificate of your own (an internal CA, or ACME run by something else), unset
`QUARK_INSECURE` and set `QUARK_TLS_CERT` and `QUARK_TLS_KEY` to the PEM certificate and key, or pass
`quark serve --tls-cert <path> --tls-key <path>`. Quark then writes no self-signed pair, and a pair
replaced on disk reaches the next connection without a restart: replace the certificate and the key
together. Setting one without the other, a pair that does not load, or either combined with
`QUARK_INSECURE` stops `quark serve` at startup with an error naming the flag.

## Behind a proxy

Quark rate-limits login, setup and account recovery per client IP. It takes that IP from
`X-Forwarded-For`, and whether the connection was HTTPS from `X-Forwarded-Proto`, only when the
direct peer is a trusted proxy. Anyone else could put any address in those headers.

`QUARK_TRUSTED_PROXIES` is a comma-separated list of IPs and CIDRs, such as
`10.244.0.0/16,192.168.1.10`. Unset, it defaults to `127.0.0.1,::1` so a loopback reverse proxy
can forward client headers. Setting `QUARK_TRUSTED_PROXIES` replaces that default rather than adding
to it, so keep `127.0.0.1,::1` in the list if a loopback proxy still forwards requests. An entry that
is neither an IP nor a CIDR stops `quark serve` at startup with an error naming it.

Behind an ingress controller or a load balancer that connects from inside your network, set it to
that proxy's address range. Left unset, every client looks like the proxy, they all share one
rate-limit bucket, and one client guessing passwords locks everyone else out of login. Do not set it
wider than the proxy: a peer inside the range can claim any client IP.

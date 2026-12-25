# Mounting Quark as a network drive over WebDAV

<!-- cspell:ignore webdavs davs davfs GVFS PROPFIND PROPPATCH MKCOL AppleDouble NFD NFC FileSizeLimitInBytes BasicAuthLevel getetag getcontentlength lockdiscovery multistatus oplocks inplace httptest ENOSPC litmus MiXplorer DAVx5 cert4android Crockford tsnet MagicDNS ETager ContentTyper BIGSERIAL -->

**Status: Implemented** (#3700, part of #3619; settled architecture and `litmus` compliance runbook live in
[`docs/architecture/webdav.md`](../architecture/webdav.md)). The historical design evaluation and [owner calls](#open-questions-for-the-owner)
from the original proposal remain below for context.

## The decision in short

A household member should be able to open their Quark files straight from macOS Finder, Linux file managers, Android
file apps, and (once certificate trust is settled) Windows File Explorer, with the exact same permissions, trash, and
live updates they get in the Quark app.

1. **Serve WebDAV (RFC 4918, Class 1 and 2) in process on the existing HTTPS port under `/dav/`, using
   `golang.org/x/net/webdav` already in `go.mod` with Quark's own write handlers.** `golang.org/x/net v0.65.0` and
   `golang.org/x/text v0.45.0` are already direct requirements in `go.mod`, so this adds **zero new Go dependencies**.
   The library handles XML, `PROPFIND`, `PROPPATCH`, `OPTIONS`, `LOCK`, and `UNLOCK`; Quark owns every method that
   writes or deletes data (`PUT`, `DELETE`, `MKCOL`, `MOVE`, `COPY`) so files stream directly through `pkg/vfs`,
   never buffer in memory, land in trash on delete, and fire the same events as the app.
2. **Authenticate with per-device app passwords — never the login cookie or the account's auth key.** Native OS mount
   clients and Android WebDAV apps speak HTTP Basic Auth and cannot use Quark's `SameSite=Strict` session cookie or
   run client-side Argon2id auth-key derivation. Users generate random ~100-bit per-device app passwords in
   **Settings → Network drive** (shown once, stored SHA-256 hashed in PostgreSQL, scoped `read` or `read-write`,
   revocable individually, never accepted on `/api/v0/*`). `/dav/` ignores cookies and Bearer tokens, sends no CORS
   headers, enforces the `files` app grant (`authutil.AppFiles`), and shares the persistent PostgreSQL `LoginGuard`.
3. **One permission and visibility model.** `/dav/files/` and `/dav/drives/<serial>/` expose the real tree filtered by
   `accessutil` (`404` for unreadable paths, `403` for read-only, home and group roots protected), hide the caller's
   locked private photos through `visibilityutil.View.Servable`, hide Quark internal bookkeeping directories through
   `storageutil.IsInternalName`, and structurally exclude the vault (which lives in PostgreSQL ciphertext, not a VFS
   namespace).
4. **Zero-buffering streaming and honest resume semantics.** `GET`/`HEAD` pass `vfs.File` (`io.ReadSeeker` +
   `io.ReaderAt`) straight to `http.ServeContent`. `PUT` streams `r.Body` directly into `vfs.VFS.Write`
   (`storageutil.WriteFileAtomic`), checking `vfs.SpaceReporter.FreeSpace` upfront for `507 Insufficient Storage` and
   deleting the temp file if a connection drops mid-transfer. Standard RFC 4918 `PUT` has no byte-offset resume:
   dropped transfers clean up and restart from byte 0, partial `PUT` (`Content-Range`) is refused with `400`, and
   multi-gigabyte uploads on flaky links continue to use the Quark app's resumable upload sessions (#1629).
5. **HTTPS only, riding today's direct TLS 1.3 remote-access path.** Plain HTTP on the LAN is refused with `403` and
   no `WWW-Authenticate` challenge. Remote access on `origin/main` already runs through host `tailscaled` directly to
   Quark's HTTPS/TLS 1.3 listener (`X25519MLKEM768`, #5245) — no port-80 proxy, no public listener, and no router
   ports. macOS, Linux, and Android work with Quark's self-signed certificate today; Windows File Explorer rejects
   untrusted certificates without prompting, so we recommend shipping macOS, Linux, and Android first and adding a
   name-constrained per-Quark root CA for Windows in a dedicated follow-up.
6. **Off by default.** Controlled by an admin setting (`networkDriveEnabled` in `settingsutil.Store`), off on every
   Quark until an admin enables it (and gated behind a security review before users are offered it).

## Why the last two attempts died

Quark has tried network-drive mounting twice before, and both implementations were removed:

| Attempt | Added | Removed | What killed it |
| --- | --- | --- | --- |
| WebDAV | #854 | #1559 / #1570 (2026-08-21) | Sign-in was never hardened: #859 (Basic auth), #860 (app passwords), and #861 (token as password) stayed open, and the `/dav` carve-out inside `requireAuth` became the riskiest line in the middleware. |
| SMB (Samba) | #417, #782, #783 | #1703 / #1731 (2026-09-04) | Setup needed root (`apt-get`, `smb.conf`, `smbpasswd`, `systemctl`), while Quark runs unprivileged as `quark` (#836). Samba was not on the appliance image, port 445 was closed, the share ignored USB drives, setup routes were not admin-only (#1541), and Samba read raw disk directly around `accessutil`, trash, and events. |

Three rules follow from that history and govern every decision below:

1. **Nothing outside the `quark` process.** No extra daemon, no root setup step, no new port. Everything runs on the
   existing HTTP/HTTPS listener.
2. **Hardened auth ships in v1, not as a follow-up.** Per-device app passwords, lockout integration, transport checks,
   and isolation tests ship before the switch is ever turned on.
3. **One filesystem and permission stack.** Every byte moves through `pkg/vfs`, `internal/files`, `accessutil`, and
   `visibilityutil`, so the mount can do exactly what the Files app can do for that account and nothing else.

## Context: what already exists on `origin/main`

An earlier proposal relocated into #3700 predated Quark's move to PostgreSQL, vertical domain packages, persistent
lockouts, per-user app grants, private photo locks, and host `tailscaled` over TLS 1.3. The table below reflects the
actual codebase on `origin/main`:

| Area | What exists on `origin/main` | How WebDAV builds on it |
| --- | --- | --- |
| **Dependencies** (`go.mod`) | `golang.org/x/net v0.65.0` and `golang.org/x/text v0.45.0` are **already direct requirements**. No WebDAV server code exists in the repo (`BACKEND-CLEANUP.md` notes it as a spike). | **Zero new Go dependencies** for WebDAV (`golang.org/x/net/webdav`) or Unicode normalization (`golang.org/x/text/unicode/norm`, already used by `storageutil.FoldName`). |
| **VFS layer** (`pkg/vfs/vfs.go`, `pkg/vfs/internal/hostfs/hostfs.go`, `pkg/util/storageutil/durable.go`) | One namespace per managed drive: `files` (internal) and `files:<serial>` (USB), via `vfs.FilesFS` / `vfs.FilesNamespace`. `vfs.File` implements `io.ReadCloser`, `io.Seeker`, `io.ReaderAt`. `VFS.Write` streams through `storageutil.WriteFileAtomic` (`.vfs-write-*` temp + `fsync` + atomic rename + dir `fsync`). Optional interfaces already exist: `Trasher`, `SpaceReporter` (`FreeSpace`), `TimeSetter` (`SetModTime`), `FileMover`, `Walker`, `HostPather`. | Direct streaming `GET`/`HEAD` (`http.ServeContent`), atomic streamed `PUT` with upfront `FreeSpace` -> `507` check, `PROPPATCH` mtime via `TimeSetter`, and trash via `Trasher` — **no new VFS interfaces needed** (matching `BACKEND-CLEANUP.md`). |
| **File mutations, trash, and versions** (`internal/files/files.go`, `internal/files/upload.go`, `internal/trash/`, `internal/versions/store.go`) | `files.DeleteFiles` trashes via `vfs.Trasher` (`TrashedBy`) and calls `trash.FinishDelete` (moves access rows and book edits into trash, cleans album/favorite/reading rows, publishes `EventDelete` + `EventTrashChanged`). `files.MoveFile` moves within or across drives, carries photo/reading/playlist/access rows, runs `BeforeOverwrite`, and publishes `EventMove` + `EventAccessChanged`. `files.CreateFolder` publishes `EventNewFolder`. `files.SetModifiedTime` sets mtime and publishes `EventUpload`. `versions.IsVersioned` currently snapshots `.qdoc`, `.qsheet`, and `.qslide` only (`AutoSnapshotInterval = 10m`, `MaxStoreBytes = 256 MiB`). | WebDAV `DELETE`, `MOVE`, and `PROPPATCH` mtime call `internal/files` directly. `PUT` and `MKCOL` need small WebDAV-specific wrappers: `files.Destination.WriteFile` calls `storageutil.SafeFileName` (which silently rewrites characters like `:` to `_`), and `files.CreateFolder` treats an existing directory as success — WebDAV must preserve exact valid names and return `409` on `MKCOL` over an existing or missing-parent path. |
| **Access, app grants, and visibility** (`pkg/util/accessutil/accessutil.go`, `internal/apiutil/`, `pkg/util/visibilityutil/visibilityutil.go`) | `accessutil.Canonical` normalizes paths; `accessutil.Load` loads a principal's `path_access` rows once per request; `Access.Check(serial, path, level)` resolves symlinks and distinguishes `Readable` (`404`) from `Allowed` (`403`); `accessutil.VisibleChildren` filters directory listings; `IsHomeRoot`/`IsGroupRoot` protect `users/<name>` and `groups/<name>` (JN-FB-037); `GrantOwnerIfNeeded` grants ownership on creates in shared folders. `middleware.RequireApp` / `authutil.HasAnyApp` (#4115) gates per-user app access (`authutil.AppFiles`). `visibilityutil.View.Servable` (#3499) blocks an account's locked private photos (unlocking requires an interactive session — `ErrNoSession` on HTTP Basic). | Every `/dav/` request checks account `active` status, `authutil.HasAnyApp(..., authutil.AppFiles)`, `accessutil.Access.Check`, and `visibilityutil.View.Servable` (locked). Vault data lives in PostgreSQL (`internal/vault/`), never a VFS namespace, so it is structurally unreachable. |
| **Router layout** (`internal/server/routes.go`, `internal/sites/routes.go`, `internal/server/middleware/middleware.go`) | Vertical domain packages live under `internal/<domain>/`. `requireAuth` only runs on `/api/*`. `sites.Register(engine, siteDeps)` mounts `/sites/<slug>/*path` directly on `engine` outside `/api/v0`. | Mount `/dav/*` via `dav.Register(engine, davDeps)` from `internal/dav/`, with its own dedicated middleware chain — **zero carve-outs in `requireAuth`**. |
| **Auth, scoped keys, and lockouts** (`pkg/util/authutil/`, `pkg/util/ratelimitutil/ratelimitutil.go`, `internal/auth/routes.go`) | Client-side Argon2id auth keys (#2687) mean the server never sees raw passwords. `LoginGuard` (#3578, #2967) is now **persistent in PostgreSQL** (`login_guard_records`, `login_guard_known`) with hashed keys, exponential backoff (30 s to 15 m), and fail2ban-ready `sign-in failed` slog lines (`pkg/util/authutil/helpers.go:327`). `authutil.CalendarLinkKey` (`pkg/util/authutil/calendar_key.go`, #4872) establishes the PostgreSQL pattern for scoped, SHA-256-hashed, throttled-`last_used_at` credentials. | App passwords follow the same PostgreSQL hashed-credential pattern, plug straight into the existing persistent `LoginGuard`, and add a 90-day revoked-hash grace check so a stale mount cannot lock its owner out of the app. |
| **Events and ingestion** (`pkg/util/eventbus/`, `internal/server/ingestion.go`, `internal/server/server.go`) | `eventbus.Bus` feeds `/api/v0/events`, the unified `ingestionSystem` (`file_index`, content FTS, music, books, photo hashes/EXIF, thumbnail warming), `versions.Store.Watch`, `photos.EditStore.Watch`, `albums.Watch`, and cross-instance PostgreSQL `LISTEN/NOTIFY` (`eventbus.PostgresRelay`, #2965). `queuedSubscriber` already coalesces same-path events (`defaultMaxPending = 4096`) and falls back to `EventResync`. | Calling `internal/files` (and publishing `EventUpload` on `PUT`/`COPY` and `EventNewFolder` on `MKCOL`) keeps every index, thumbnail, and open client automatically synchronized. |
| **TLS, HTTP server, and remote access** (`pkg/util/tlsutil/tlsutil.go`, `pkg/util/serverutil/http_server.go`, `internal/settings/remote.go`, `docs/custom-domain.md`) | `tlsutil.EnsureSelfSignedCert` generates a 365-day ECDSA P-256 leaf cert covering `localhost`, hostname, `.local`, and LAN IPs; the app pins its SHA-256 (#2721). `serverutil.NewHTTPServer` sets `ReadHeaderTimeout: 10s`, `IdleTimeout: 2m`, and **no `ReadTimeout`/`WriteTimeout`**. Remote access controls host `tailscaled` via LocalAPI (kernel WireGuard) and serves **HTTPS directly on port 443** (`tailnetURL` with TLS 1.3 `X25519MLKEM768`, #5245) — there is no port-80 loopback proxy anymore. Custom domains (#1558) are tailnet-only CNAMEs. | `/dav/` checks TLS (`c.Request.TLS != nil` or `X-Forwarded-Proto: https` from `serverutil.IsTrustedProxy`, matching `internal/auth/routes.go:634`) or loopback for dev. Remote WebDAV connections ride the same HTTPS/443 listener with real peer IPs — no `X-Quark-Transport` header needed. |
| **Settings, diagnostics, and Avahi** (`pkg/util/settingsutil/`, `internal/settings/`, `internal/system/doctor.go`, `nix/modules/appliance.nix`) | `featureflagutil` was retired (#4596); appliance toggles live as rows in PostgreSQL `settings` via `settingsutil.Store` (like `SharedScreens`). `GET /api/v0/doctor` (#1655) is already shipped. `quark install` was deleted (#4683); Avahi runs on NixOS with `_quark._tcp` and `disable-user-service-publishing = false` already enabled (`nix/modules/appliance.nix:128`). | Store `networkDriveEnabled` (default `false`) in `settingsutil.Store`, expose diagnostics in `doctorutil`, and publish `_webdavs._tcp` dynamically via Avahi D-Bus (`org.freedesktop.Avahi`) when enabled — zero NixOS image changes required. |
| **Hidden names and temp cleanup** (`pkg/util/storageutil/storageutil.go`, `internal/server/server.go`) | `storageutil.IsInternalName` hides `.trash`, `.quark-versions`, `.quark-originals`, `.quark-avatars`, `.quark-emoji`, `.quark-client-thumbnails`, `.quark-uploads`, `.vfs-write-*`, etc. `storageutil.FoldName` already performs Unicode NFC + case folding. `reapStaleFileTemps` cleans orphaned `.vfs-write-*` temps older than 24 h. | Add one sibling predicate `storageutil.IsOSMetadataName` for `._*`, `.DS_Store`, `desktop.ini`, and `Thumbs.db`; reuse `IsInternalName` and `FoldName` directly in `internal/dav/`. |

## Decision 1: protocol, library, package layout, and zero-buffering streaming

### Protocol choice

| Option | No root, no extra daemon | Built into desktop OSes & Android apps | Goes through `pkg/vfs` & `accessutil` | Verdict |
| --- | --- | --- | --- | --- |
| **WebDAV in the `quark` process** *(recommended)* | Yes: routes on the existing HTTPS listener | Finder, File Explorer (WebClient), GNOME Files (GVFS), KDE Dolphin (KIO), `davfs2`, Android SAF apps (Material Files, DAVx5, Solid Explorer, MiXplorer) | Yes | **Recommended** |
| SMB via Samba | No: root config, extra daemon, port 445 | Yes | No: reads disk directly | Removed once (#1703); same blockers stand |
| SMB in Go, in process | Privileged port 445; unit has `CAP_NET_BIND_SERVICE` | Yes | Yes | No mature maintained Go SMB2/3 server; signing, oplocks, and leases are a huge security surface |
| SFTP in process | Needs second port and SSH stack | No: Finder and Explorer lack built-in SFTP mount | Yes | Fails "nothing extra to install" on desktop |
| NFS | Kernel server, root exports | Not on Windows Home or Android | No | No |

WebDAV is the only protocol that runs unprivileged inside `quark`, rides the existing HTTPS/443 listener (both on LAN
and over remote access), enforces `pkg/vfs` and `accessutil` on every byte, and connects natively from macOS, Linux,
Windows, and standard Android file apps.

### Library choice

`golang.org/x/net/webdav` (at `v0.65.0`, already a direct dependency in `go.mod`) provides `Handler`, `FileSystem`,
`LockSystem` (with `NewMemLS`), `ETager`, `ContentTyper`, `DeadPropsHolder`, RFC 4918 XML marshaling (`207
Multi-Status`), `If:` header evaluation, and `DAV: 1, 2` support (which Finder requires to mount read-write).

However, `golang.org/x/net/webdav`'s own package doc explicitly warns: *"This package is not hardened against
malicious clients."* Reading its implementation shows six gaps that Quark must close:

1. **`handlePut` commits partial uploads on error.** It copies `r.Body` into the opened file and then calls `Close()`
   even when `io.Copy` failed (`webdav.go`). A VFS adapter that commits on `Close()` would persist truncated files.
2. **`handlePut` ignores `If-Match` / `If-None-Match`** and returns `201 Created` even when overwriting an existing
   file.
3. **`handleDelete` calls `FileSystem.RemoveAll`**, which permanently deletes instead of moving to Quark's trash with
   `TrashedBy`, access-row moves, and `EventDelete` / `EventTrashChanged`.
4. **`handleCopyMove` calls `Rename` / recursive `OpenFile`**, bypassing `files.MoveFile` (which carries photo,
   reading, playlist, and access rows across drives) and skipping `EventMove` / `EventUpload` and recursion bounds.
5. **`handlePropfind` allows `Depth: infinity`**, which lets one request walk an entire drive, and does not bound XML
   request bodies.
6. **`NewMemLS` locks are global and token-only.** Any authenticated user who sees a lock token can refresh or unlock
   another user's lock, and `lockdiscovery` exposes the raw `<D:owner>` XML submitted by the client.

| Option | For | Against |
| --- | --- | --- |
| **`golang.org/x/net/webdav` for XML/`PROPFIND`/`PROPPATCH`/`OPTIONS`/`LOCK`/`UNLOCK`, Quark's own handlers for `GET`/`HEAD`/`PUT`/`DELETE`/`MKCOL`/`MOVE`/`COPY`** *(recommended)* | **Zero new dependencies** (`golang.org/x/net v0.65.0` is already direct in `go.mod`); Go-team maintained; handles the tricky RFC 4918 XML and `If:` header grammar while Quark controls every file read, write, move, copy, and delete. | Thin glue layer needed to call `LockSystem.Confirm` from Quark's write handlers. |
| `github.com/emersion/go-webdav` | Clean API; includes CalDAV/CardDAV. | New third-party dependency; lacks built-in Class 2 `LOCK`/`UNLOCK` support (Finder mounts read-only without Class 2). |
| Hand-written WebDAV on Gin | Full control, zero dependencies. | Thousands of lines of RFC 4918 XML, namespaces, `207 Multi-Status`, and `If:` header parsing to write and maintain — where WebDAV interoperability bugs live. |

**Recommendation:** Use `golang.org/x/net/webdav` (already in `go.mod`) strictly behind Quark's own pre-guards
(refusing `Depth: infinity` with `403 propfind-finite-depth`, capping XML request bodies at 1 MiB via
`http.MaxBytesReader`) and delegate **only** `OPTIONS`, `PROPFIND`, `PROPPATCH`, `LOCK`, and `UNLOCK` to it. Serve
`GET`, `HEAD`, `PUT`, `DELETE`, `MKCOL`, `MOVE`, and `COPY` from Quark's own handlers in `internal/dav/`, sharing the
same `LockSystem` (`Confirm`) and `accessutil`/`visibilityutil` checks.

### URL and package layout

- **URLs (outside `/api/v0`):**
  - `https://<quark>/dav/files/` — internal drive (`vfs.FilesNamespace("")`).
  - `https://<quark>/dav/drives/<serial>/` — each attached USB drive (`vfs.FilesNamespace(serial)`). Each drive gets
    its own mount URL so an unplugged USB drive does not appear as an empty or broken subfolder inside the internal
    drive mount.
  - `https://<quark>/dav/files/users/<username>/` — optional direct mount URL to the caller's own home folder (shown
    alongside the drive root in Settings for users who only want their personal files).
  - `/dav` and `/dav/` return `404` or a minimal collection listing of the mount points (`files/`, `drives/`) depending
    on method; mounting `/dav/files/` directly is the documented path.
- **Package layout (matching `AGENTS.md` vertical domain structure):**
  - `internal/dav/` — `routes.go` (`Register(engine, deps)` mounted directly on `*gin.Engine` outside `/api/v0`,
    mirroring `internal/sites/routes.go`), `middleware.go` (TLS/loopback check, Basic app-password auth, `LoginGuard`,
    `AppFiles` grant, no cookies/Bearer/CORS), `fs.go` (`webdav.FileSystem` adapter over `pkg/vfs`, `accessutil`, and
    `visibilityutil`), `handlers.go` (`GET`, `HEAD`, `PUT`, `DELETE`, `MKCOL`, `MOVE`, `COPY`), `locks.go` (per-user
    `webdav.LockSystem` wrapper), `names.go` (NFC normalization, case-collision check via `storageutil.FoldName`,
    hidden/OS-metadata rules).
  - `pkg/util/authutil/app_passwords.go` — create, list, revoke, bulk-revoke, and authenticate app passwords against
    PostgreSQL (sibling to `pkg/util/authutil/calendar_key.go`).
  - `internal/auth/app_passwords.go` — authenticated `/api/v0/auth/app-passwords` routes (`GET`, `POST`, `DELETE
    /{id}`) on the existing auth router with full Huma OpenAPI specs.
  - `internal/settings/` & `pkg/util/settingsutil/` — `PUT /api/v0/settings/network-drive` (admin-only) and
    `networkDriveEnabled` field in `settingsutil.Store` (default `false`), surfaced in `GET /api/v0/settings/public`
    and `GET /api/v0/doctor`.
  - `internal/server/deps.go` — add `DAVLocks *dav.LockManager` (or interface) to `server.Deps` so tests build
    isolated harnesses with zero globals.

### Streaming and memory discipline

Every data path follows the `AGENTS.md` streaming rules ("a 4 GiB file must cost megabytes of heap, not gigabytes"):

- **Never call `io.ReadAll`, `os.ReadFile`, `c.GetRawData()`, or accumulate file bytes in a `bytes.Buffer`.**
- **`GET` and `HEAD`:** Open the file via `fsys.Open(ctx, relPath)`, which returns a `vfs.File` (`io.ReadCloser` +
  `io.Seeker` + `io.ReaderAt`). Pass it straight to `http.ServeContent(w, r, info.Name, info.ModTime, file)` with
  `Cache-Control: no-cache` and a strong `ETag` (derived from `info.ContentHash` when present, else `size +
  modTimeNano`). That delivers `Accept-Ranges: bytes`, partial `206` responses, `If-Range`, `If-Modified-Since`, and
  `If-None-Match` with constant memory. Always `defer file.Close()`.
- **`PUT`:** Stream `r.Body` directly into `vfs.VFS.Write(ctx, relPath, r.Body, opts)` (`storageutil.WriteFileAtomic`
  streams via `io.Copy` into a `.vfs-write-*` temp file, `fsync`s the file, atomically renames it, and `fsync`s the
  parent directory). Do **not** route WebDAV `PUT` through `files.Destination.WriteFile` blindly: line 752 of
  `internal/files/upload.go` runs `storageutil.SafeFileName`, which silently rewrites characters such as `:` or `*`
  into `_` — breaking a WebDAV client that just `PUT` a specific URL and immediately `PROPFIND`s it. Instead,
  validate the path segment in `internal/dav/names.go` (rejecting NUL, control characters, path separators, `.`, `..`,
  and `storageutil.IsInternalName` with `400`/`403`), stream through `vfs.VFS.Write`, run the `BeforeOverwrite` hook
  and `accessutil.GrantOwnerIfNeeded`, and publish `EventUpload`.
- **`COPY`:** Stream file-by-file via `vfs.VFS.Copy` (same drive) or `vfs.CopyBetween` (cross-drive) — both stream
  atomically through `VFS.Write` with constant heap. Enforce explicit bounds on recursive directory `COPY` (max 10,000
  entries, max depth 64, and `ctx.Done()` checks) so a crafted `COPY` cannot exhaust disk or hold a goroutine forever.
- **Non-file bodies are bounded:** Wrap `PROPFIND`, `PROPPATCH`, and `LOCK` request bodies in `http.MaxBytesReader(w,
  r.Body, 1<<20)` (1 MiB). Go's `encoding/xml` does not expand external entities, preventing XXE.
- **`Depth: infinity` refused:** Reject `PROPFIND` with `Depth: infinity` (or absent `Depth`, which RFC 4918 §9.1
  defaults to `infinity`!) with `403 Forbidden` and the standard `<D:error><D:propfind-finite-depth/></D:error>` XML
  body. Finder, Explorer, GVFS, KIO, `davfs2`, Material Files, and DAVx5 all request `Depth: 0` or `Depth: 1` (or fall
  back cleanly on `propfind-finite-depth`).
- **HTTP server timeouts:** `pkg/util/serverutil/http_server.go` already leaves `ReadTimeout` and `WriteTimeout` unset
  (only `ReadHeaderTimeout: 10s` and `IdleTimeout: 2m` are set), so multi-hour transfers over slow links are never cut
  off.

## Decision 2: authentication (Finder, Windows Explorer, Linux, and Android file apps)

### Why login cookies and auth keys do not work

| Client | Auth methods supported natively | Can it use Quark's `session` cookie? | Can it run Quark's Argon2id auth-key derivation (#2687)? |
| --- | --- | --- | --- |
| **macOS Finder** (`Connect to Server`) | HTTP Basic Auth (stored in Keychain) | No | No |
| **Windows File Explorer** (`WebClient`) | HTTP Basic Auth over HTTPS (stored in Credential Manager) | No | No |
| **Linux (GNOME Files / GVFS, KDE Dolphin / KIO, `davfs2`)** | HTTP Basic Auth (stored in GNOME Keyring / KWallet / `secrets`) | No | No |
| **Android file apps** (Material Files, DAVx5 WebDAV Mounts, Solid Explorer, MiXplorer, Round Sync) | HTTP Basic Auth over HTTPS (stored in app encrypted prefs / Android Keystore) | No | No |

Additionally, honoring the browser's `session` cookie on `/dav/` would be a **security flaw**: a browser automatically
attaches cookies to requests, so a malicious webpage could attempt cross-origin WebDAV requests. And accepting the
account's raw password is impossible anyway (the server never receives raw passwords since #2687), while accepting the
44-character base64 auth key on `/dav/` would store the user's full account credential inside every OS keychain and
cannot be revoked per device without changing the account password.

| Credential option | Revocable per device | Safe if a laptop/phone is lost | Typeable in an OS / Android dialog | Verdict |
| --- | --- | --- | --- | --- |
| Account password (#859) | No | No | Yes | **Refused** (server never sees password since #2687; forbidden by #3619) |
| Account auth key (used by `/api/` Basic today) | No | No (controls whole account) | No (44-char base64 from CLI) | **Refused on `/dav/`** |
| Session cookie / Bearer token | Per session | No (reaches `/api/`, settings, vault metadata) | No (OS clients cannot hold it; cookie adds CSRF risk) | **Refused on `/dav/`** |
| **Per-device app passwords (#860)** | **Yes** | **Yes** (revoke that one device; scoped to mount only) | **Yes** (grouped unambiguous letters/digits) | **Recommended** |

### Per-device app passwords

Following the PostgreSQL hashed-credential pattern already established by `pkg/util/authutil/calendar_key.go` (#4872):

- **Creation flow:** In **Settings → Network drive → New app password**, the user enters a device label (e.g.
  *"MacBook"*, *"Pixel 8"*, *"Work laptop"*, 1–64 printable characters) and chooses a scope (**Read and write** or
  **Read only**). Creating an app password requires re-entering the account's auth key (matching `PUT /auth/password`
  and `PUT /auth/recovery-key`), so a briefly unlocked browser tab or stolen session cannot mint a long-lived credential.
  Wrong auth keys return `403` and count against `LoginGuard`. Listing and revoking require only a normal signed-in
  session.
- **Secret format:** 20 characters from a 32-character unambiguous Crockford-style alphabet (digits `2`–`9` and lowercase `a`–`z`, omitting look-alike characters `0`/`o` and `1`/`i`/`l`), displayed once in five groups of four (`k7mq-9xpt-4wvn-8rjb-2hcf`) with a one-tap Copy button. That gives **100 bits of entropy** while remaining easy to read off a phone screen and type into Finder, Windows, or an Android app. On verification, dashes and whitespace are stripped and input is lowercased.
- **Storage (PostgreSQL):** New migration pair (`NNN_app_passwords.up.sql` / `.down.sql` in `internal/db/migrations/`)
  adding `app_passwords`:
  - `id` (`BIGSERIAL PRIMARY KEY`), `user_id` (`BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE`),
  - `label` (`TEXT NOT NULL`), `scope` (`TEXT NOT NULL CHECK (scope IN ('read', 'read-write'))`),
  - `secret_hash` (`TEXT NOT NULL UNIQUE`, `"sha256:" + hex(sha256(normalized_secret))`),
  - `created_at` (`TIMESTAMPTZ NOT NULL DEFAULT NOW()`),
  - `last_used_at` (`TIMESTAMPTZ`),
  - `revoked_at` (`TIMESTAMPTZ`).
  - Storing credentials in PostgreSQL (never on the data drive) upholds #1861: moving a drive to another machine never
    carries sign-in secrets. A fast SHA-256 hash is appropriate for a 100-bit random secret (same reasoning as #2765
    for auth keys and #4872 for calendar link keys), verified with `subtle.ConstantTimeCompare` so per-request Basic
    Auth adds one indexed lookup and zero bcrypt CPU overhead.
  - Limit per account: **25 active app passwords** (prevents unbounded rows; more than enough for every laptop,
    desktop, and phone).
- **Username & lookup:** The user signs in with their normal Quark username (compared lowercased, since Windows
  Explorer preserves case as typed) and the app password. The server hashes the normalized secret, looks up the row by
  `secret_hash`, verifies constant-time equality and `row.UserID == user.ID`, and checks `user.Status == "active"`.
  `last_used_at` is throttled to at most once per minute per row (matching `calendarKeyTouchInterval` in
  `pkg/util/authutil/calendar_key.go:34`).
- **Scope isolation & app grants:**
  - App passwords are **only** checked by `internal/dav/middleware.go` — they are never accepted on `/api/v0/*`,
    `/api/v0/events`, settings, chat, or the vault.
  - `/dav/` ignores cookies, Bearer tokens, query tokens, and calendar keys, and sends **no CORS headers** (and
    rejects `OPTIONS` preflight without auth or answers `DAV: 1, 2` only to authenticated clients).
  - Read-only app passwords (`scope = "read"`) receive `403 Forbidden` on every mutating method (`PUT`, `DELETE`,
    `MKCOL`, `MOVE`, `COPY`, `PROPPATCH`, `LOCK`, `UNLOCK`).
  - **Files app grant (#4115):** Every `/dav/` request verifies `authutil.HasAnyApp(ctx, q, userID, authutil.AppFiles)`.
    An account whose admin did not grant the Files app receives `403 Forbidden` even if it somehow held an earlier app
    password.
  - **TOTP interaction:** An app password works on accounts with TOTP enabled without prompting for a 6-digit code
    (OS mount dialogs cannot perform interactive 2FA). Because creating an app password requires an already-authenticated
    session (which already passed TOTP) plus the account's auth key, and every app password is scope-limited and
    individually revocable, this matches standard app-password security and Quark's existing `CalendarLinkKey` model.
- **Revocation lifecycle:**
  - Individual revocation from **Settings → Network drive** sets `revoked_at = NOW()` and takes effect on the very next
    request.
  - Bulk revocation runs automatically in `authutil.Recover` (`/auth/recover`), `authutil.DisableUser`, and
    `authutil.DeleteUser` (cascade).
  - Changing the account password (`PUT /auth/password`) does **not** revoke app passwords — device independence is
    part of their design (and Settings reminds the user they can revoke individual mounts if desired).
  - A periodic maintenance task (`runPeriodically`, matching `session-purge` in `internal/server/server.go:368`)
    hard-deletes rows where `revoked_at < NOW() - INTERVAL '90 days'`.

### Lockout and rate limiting

- **Shared persistent `LoginGuard`:** `internal/dav/middleware.go` runs `deps.LoginGuard.Check(attempt)` before
  looking up credentials, and calls `RecordFailure` / `RecordSuccess` afterward, keyed by lowercased username and
  `ratelimitutil.ExtractIP(c.ClientIP())`. Locked-out requests receive `429 Too Many Requests` with `Retry-After`.
  Failed guesses log through the exact same `sign-in failed ip=…` slog line so host-side fail2ban rules and persistent
  PostgreSQL lockouts (#3578, #2967) protect `/dav/` and `/api/v0/auth/login` together.
- **90-day revoked-password grace (preventing self-lockout):** Finder, Windows Explorer, and Android file managers
  aggressively retry cached credentials in parallel when a password is revoked. If those retries counted as guesses, a
  sleeping laptop with a revoked password would lock its owner out of the Quark app from their home IP. Keeping
  revoked rows (with `revoked_at` set) for **90 days** lets the middleware recognize a revoked secret belonging to that
  user and return `401 Unauthorized` **without calling `LoginGuard.RecordFailure`**. Any unknown secret still counts
  as a failure normally.

## Decision 3: per-account visibility, sharing, hidden paths, and naming

### Tree layout

| Option | For | Against |
| --- | --- | --- |
| **Real tree filtered by `accessutil`** *(recommended)* | Paths match the app's breadcrumbs and links 1:1; homes (`users/<name>`), group folders (`groups/<name>`), and arbitrary shares work with zero translation; no name collisions between two shares with the same folder name. | Mounting `/dav/files/` shows `users/` and `groups/` at the top, one click above `users/<name>/`. |
| Virtual root (`My files`, `Groups`, `Shared with me`) | Mirrors sidebar shortcuts. | Virtual roots cannot be written to or renamed; two shared folders named `Photos` collide; creates a second path namespace to maintain alongside `accessutil`. |
| User's home as the only mount root | One click less for personal files. | Cuts off group folders (`groups/everyone`, family groups) and shared folders unless mounted separately. |

**Recommendation:** Expose the real tree at `/dav/files/` (and `/dav/drives/<serial>/`), filtered identically to
`internal/files/files.go` (`ListFiles`), **and** offer the user's home URL `https://<quark>/dav/files/users/<name>/` as
a second copyable address in Settings for anyone who only wants their own folder.

### Per-request access and visibility pipeline

Every `/dav/` request runs the exact same guards as `internal/files`:

1. **Canonicalization:** `accessutil.Canonical` strips leading/trailing slashes and collapses `..`, `%2e%2e`, and
   doubled slashes before any lookup. `pkg/vfs` enforces a second escape guard (`vfs.ErrPermissionDenied`), and
   `Access.Check` resolves symlinks via `storageutil.ResolvePending` / `EvalSymlinks` so a symlink inside a shared
   folder can never escape outside granted paths.
2. **Load once:** `accessutil.Load` loads the caller's `path_access` rows once per request. `Access.Check(serial, path,
   level)` requires `accessutil.Read` for `GET`, `HEAD`, and `PROPFIND`, and `accessutil.Write` for `PUT`, `MKCOL`,
   `DELETE`, `PROPPATCH`, `LOCK`, `UNLOCK`, both source and destination of `MOVE`, and the destination of `COPY`
   (source of `COPY` requires `Read`).
3. **404 vs 403 (no existence leaks):** `!check.Readable` returns **`404 Not Found`**, never `403`, matching
   `apiutil.CheckAccess` so a member cannot probe whether another person's folder or file exists. `check.Readable &&
   !check.Allowed` (or a `read`-scoped app password on a write method) returns **`403 Forbidden`**.
4. **Filtered `PROPFIND` listings:** Directory children pass through `accessutil.VisibleChildren`, so a non-admin sees
   only their own `users/<name>`, homes containing a share granted to them (via `HasBeneath` breadcrumb visibility),
   their own groups under `groups/`, and explicitly shared paths. An admin sees **All files** just as in the app (see
   Open Question 2).
5. **Protected roots (JN-FB-037):** `accessutil.IsHomeRoot` and `accessutil.IsGroupRoot` refuse `DELETE` and `MOVE`
   with `403` for everyone, including admins; `users` and `groups` top-level folders cannot be deleted, moved, or
   written to by non-admins.
6. **Owner grants on creation:** New files and folders created via `PUT`, `MKCOL`, `COPY`, or lock-null `LOCK` call
   `accessutil.GrantOwnerIfNeeded`, matching app uploads so items created inside a shared folder can be managed by
   their creator.
7. **Unplugged USB drives:** Any path under `/dav/drives/<serial>/` where `<serial>` is not currently mounted returns
   `404` (`vfs.FilesFS` returns `vfs.ErrNotFound`, never falling back to the internal drive).
8. **Private photo collection (`visibilityutil`, #3499):** Because WebDAV requests have no interactive session that can
   unlock the private collection (`visibilityutil.ErrNoSession`), `/dav/` loads `visibilityutil.View` (always locked) via
   `visibilityutil.Load` and enforces `view.Servable(serial, relPath)` on every method and `PROPFIND` listing. Any
   photo the caller marked as private is omitted from `PROPFIND` and returns `404` on `GET`/`HEAD`/`PUT`/`DELETE`/
   `MOVE`/`COPY`, preventing a mounted laptop or phone from bypassing the private collection lock. Archived photos
   remain visible in Files just as they do in the app.
9. **Vault exclusion:** Quark's vault (`internal/vault/`) stores encrypted blobs in PostgreSQL — it is not a VFS
   namespace and does not live under the files root. `internal/dav/` resolves only `vfs.FilesNamespace(serial)`, making
   vault data structurally unreachable.
10. **Internal bookkeeping paths:** Any path with a segment matching `storageutil.IsInternalName` (`.trash`,
    `.quark-versions`, `.quark-originals`, `.quark-avatars`, `.quark-emoji`, `.quark-client-thumbnails`, `.quark-uploads`,
    `.quark-photo-presets.json`, `.quark-photo-signature.json`, `.quark-gdrive-checkpoint.jsonl`, `.vfs-write-*`,
    `.quark-probe-*`) is hidden from every `PROPFIND` listing and returns `404` on every method.

### OS metadata files (`._*`, `.DS_Store`, `desktop.ini`, `Thumbs.db`)

macOS Finder writes AppleDouble sidecars (`._<name>`) for tags/extended attributes and `.DS_Store` in folders; Windows
Explorer writes `desktop.ini` and sometimes `Thumbs.db`.

| Option | For | Against |
| --- | --- | --- |
| Reject with `403` | Keeps disk clean | Finder copies fail with error `-36` when `._*` writes are refused, and Finder tags vanish. |
| Absorb in RAM / `/dev/null` | Nothing on disk | Tags vanish on restart; clients detect mismatched sizes/missing sidecars. |
| **Store on disk, hide from Quark** *(recommended)* | Finder and Explorer work cleanly without errors; Finder tags round-trip. | Requires one shared predicate applied across Quark listings and indexes. |

**Recommendation:** Add `storageutil.IsOSMetadataName(name string) bool` matching `.DS_Store`, `._*` (AppleDouble),
`desktop.ini`, and `Thumbs.db` (case-insensitive for Windows names). Store them normally on `/dav/` (so they move and
trash with their parent folder and count toward disk space), publish **no `eventbus` events** when `/dav/` writes or
deletes them, and skip them in Files listings, recent files, `indexutil.FileIndex`, `searchutil`, photo/book/music
extractors, and thumbnails. This also cleans up USB drives that already carry these files from Mac or Windows PCs.

### Cross-OS file naming

Quark's internal disk is case-sensitive `ext4` (USB drives may be `exFAT` or `NTFS`), while Finder and Explorer are
case-insensitive, case-preserving.

- **Case collisions:** On `/dav/`, creating or moving/copying a name whose `storageutil.FoldName` (Unicode NFC +
  case-fold) collides with a different sibling (`Report.docx` next to `report.docx`) is refused with `409 Conflict`. A
  same-entry case-only rename (`report.docx` -> `Report.docx`) is allowed. Existing colliding pairs created in the app
  or on Linux remain listed as-is; user docs note that Finder/Explorer may open only one of them.
- **Unicode normalization (NFC/NFD):** macOS often sends decomposed UTF-8 (NFD) file names while Linux/Windows/Android
  send composed (NFC). New names written over `/dav/` are normalized to NFC using `golang.org/x/text/unicode/norm`
  (already a direct dependency in `go.mod`). Lookups that miss on the exact spelling try the NFC form before returning
  `404`.
- **Windows-reserved names/characters** (`\ : * ? " < > |`, trailing dot/space, `CON`, `NUL`, `COM1`…) remain legal on
  Quark and are not silently rewritten on read; user docs note that Explorer cannot open files containing them.
- **Percent-encoding:** Every `<D:href>` is percent-encoded per path segment; names containing spaces, `%`, `#`, `+`,
  `?`, non-ASCII characters, and emoji are covered in the integration test suite.

## Decision 4: locking (`LOCK` / `UNLOCK`)

macOS Finder mounts a Class 1 WebDAV server **read-only**, and Microsoft Office refuses to save documents without
Class 2 `LOCK`/`UNLOCK`. Class 2 locking therefore ships in v1.

- **Per-user lock wrapper (`internal/dav/locks.go`):** Wraps `golang.org/x/net/webdav.NewMemLS()` and records which
  `userID` created each lock token and which drive serial (`""` or `<serial>`) it belongs to (prefixing internal lock
  paths as `<serial>/<canonicalPath>` so two drives never collide).
  - A lock taken by User A **blocks User B's writes** with `423 Locked` (preventing concurrent overwrite clobbers in
    shared folders).
  - Lock tokens are **user-bound**: if User B submits User A's lock token in `If:`, `LOCK` refresh, or `UNLOCK`, the
    wrapper treats the token as nonexistent (`412 Precondition Failed` / `409 Conflict`), preventing token hijacking.
  - **`lockdiscovery` privacy:** When returning `lockdiscovery` properties to a different user, the `<D:owner>` XML
    element (which clients often populate with a full name or computer name) is stripped, showing only that the file is
    locked.
- **Bounds and expiration:**
  - Timeouts are capped at **10 minutes** (`Infinite` becomes `10m`); clients refresh active locks automatically.
  - Each user may hold at most **1,000 active locks** (`423` / `507` beyond the cap) so a misbehaving client cannot
    exhaust memory.
- **Lock-null resources:** RFC 4918 allows `LOCK` on a missing path (which Finder uses before `PUT` to reserve a new
  file), creating a zero-byte file. That creation passes through the exact same `Access.Check(Write)`, name check,
  `GrantOwnerIfNeeded`, and `EventUpload` path as `PUT`.
- **Honest v1 boundaries:**
  - **In-memory on single-host appliances:** A server restart drops active locks, and clients recover by re-locking.
    In multi-instance deployments (`deps.MultiInstance`, #2969), WebDAV requires sticky load-balancer routing per user
    or a follow-up PostgreSQL lock table (and `/dav/` can refuse or warn when multi-instance is active unless
    configured).
  - **App uploads do not honor DAV locks in v1:** Someone editing a file in Quark's web/mobile app can still save while
    Office holds a DAV lock. Documented clearly; honoring DAV locks in `internal/files` is a clean follow-up.

## Decision 5: large uploads, free-space checks, and resume

### Atomic streaming `PUT` and free-space enforcement

- **Constant-memory streaming:** `PUT` streams `r.Body` directly into `vfs.VFS.Write` (`storageutil.WriteFileAtomic`).
  Even a 4+ GiB video or disk image costs only a few MiB of heap, matching `AGENTS.md` (#1705).
- **No half-written files on disconnect or power loss:** `storageutil.WriteFileAtomic` writes to `.vfs-write-*` beside
  the target, `fsync`s the file, atomically renames it over the target, and `fsync`s the directory. If the client
  disconnects mid-upload, reading `r.Body` returns `io.ErrUnexpectedEOF` (or context cancellation), `writeFileAtomic`'s
  deferred `os.Remove(tmpName)` deletes the partial temp file, and the old target (if any) stays untouched. If power
  fails mid-transfer, `reapStaleFileTemps` (`internal/server/server.go:717`) cleans orphaned `.vfs-write-*` files older
  than 24 hours.
- **Upfront and mid-stream `507 Insufficient Storage`:**
  - Read the declared size from `Content-Length` or Finder's `X-Expected-Entity-Length` header (for chunked `PUT`s).
    Treat it strictly as a hint, never a trusted allocation bound.
  - Before reading bytes, query `vfs.SpaceReporter.FreeSpace(ctx)` (already implemented on `StorageServiceVFS` and
    `LocalVFS`). When declared length exceeds available space (keeping a small safety margin, e.g. 64 MiB on the
    internal drive so PostgreSQL and WAL do not wedge), respond `507 Insufficient Storage` immediately.
  - If the filesystem still hits `syscall.ENOSPC` mid-stream (for example during an unbounded chunked upload or
    concurrent writes), remove the temp file and return `507 Insufficient Storage`.
- **Conditional `PUT`:** Honor `If-Match` (comparing against the resource's `ETag`, returning `412 Precondition Failed`
  on mismatch) and `If-None-Match: *` (passing `vfs.WriteOptions{IfNoneMatch: "*"}` for atomic exclusive create,
  returning `412` if the target already exists). Answer `201 Created` for a new file and `204 No Content` for an
  overwrite.

### Resume behavior (explicitly documented)

- **Downloads (`GET`) resume natively:** Because `GET` serves `vfs.File` through `http.ServeContent`, byte-range
  downloads (`Range`, `If-Range`, `206 Partial Content`) work out of the box for every client, media player, and
  Android file app.
- **Uploads (`PUT`) do NOT have mid-file byte-offset resume in standard RFC 4918:**
  - Standard WebDAV `PUT` replaces a resource in one HTTP request. If a 4 GiB upload drops at 3.8 GiB, the atomic
    temp file is discarded and the client retries from byte 0. Nothing is ever corrupted or stranded half-written.
  - **Partial `PUT` (`Content-Range` on `PUT`) is explicitly refused with `400 Bad Request`** (per RFC 9110 §9.3.4) so
    a client sending a byte range on `PUT` never silently overwrites the whole file from byte 0.
  - **Non-standard chunked WebDAV extensions** (vendor-specific `/uploads/` chunking endpoints or `tus`) are
    **deliberately out of scope for v1**: Finder, Windows Explorer, GVFS, KIO, `davfs2`, and stock Android SAF
    providers do not speak them.
  - **Guidance for users:** For multi-gigabyte uploads over unreliable Wi-Fi or cellular connections, the Settings card
    and docs recommend uploading through the **Quark app**, which already implements resumable chunked uploads
    (`POST /api/v0/files/upload-sessions`, 24-hour TTL, `X-Upload-Offset` resync, SHA-256 verification, #1629).
- **Windows Explorer's 50 MB download cap:** Windows' WebClient service defaults to `FileSizeLimitInBytes = 50000000`
  and fails larger downloads with error `0x800700DF`. The server cannot override it; the Settings card (when Windows
  support is enabled) and docs explain the limit and the registry setting to raise it (up to 4 GiB) — the one registry
  note Quark ever documents, and one that never weakens security (Quark **never** recommends changing
  `BasicAuthLevel`).

## Decision 6: trash behavior, overwrites, and events published on mutations

### Trash behavior

- **`DELETE` always moves to trash.** Calling `files.DeleteFiles` moves the file or folder into the device's trash via
  `vfs.Trasher` (`TrashedBy: userID`) and runs `trash.FinishDelete`, which moves access rows and book edits into the
  trash, cleans album/favorite/reading rows asynchronously, and publishes `EventDelete` and `EventTrashChanged`.
- **Nothing on `/dav/` permanently deletes files.** Deleted items appear in Quark's Trash and can be restored from the
  app until `storageutil.TrashRetentionDays` expires (purged by the hourly `trash-purge` task).
- **Root protection:** `DELETE` on `""`, `users`, `groups`, `users/<name>`, or `groups/<name>` is refused with `403`.

### Overwrites on `PUT` and `MOVE` (`Overwrite: T`)

Desktop editors (Microsoft Office, LibreOffice, TextEdit, vim) commonly save by writing a temp file and `MOVE`-ing it
over the original with `Overwrite: T`, or sending a `PUT` over the existing file.

On `origin/main`, `versions.IsVersioned` (`internal/versions/store.go:140`) currently snapshots **only** `.qdoc`,
`.qsheet`, and `.qslide` files, with `AutoSnapshotInterval = 10m`, `MaxAutoVersions = 50`, `MaxAutoAge = 90d`, and
`MaxStoreBytes = 256 MiB` (on the internal drive only).

| Option | Behavior on WebDAV overwrite (`PUT` or `MOVE` with `Overwrite: T`) | Trade-offs |
| --- | --- | --- |
| **Option V1: Auto-snapshot regular files under `MaxStoreBytes`** *(recommended — **Owner call**)* | Call `FileVersions.Snapshot` (`KindAuto`, subject to `AutoSnapshotInterval = 10m` and `MaxStoreBytes = 256 MiB`) before replacing any regular non-OS-metadata file on the internal drive via WebDAV `PUT` or `MOVE`. | Protects users from accidental overwrites from Finder/Office without spamming Trash; 10-minute pacing prevents rapid autosaves from bloating disk; reuses `versions.Store` and its retention job as-is. Slightly widens version-history disk usage beyond `.qdoc`/`.qsheet`/`.qslide`. |
| **Option V2: Keep today's `BeforeSave` scope** | Only `.qdoc`, `.qsheet`, and `.qslide` are snapshotted; other overwrites replace atomically with no snapshot or trash entry. | Zero extra disk usage and 100% consistent with `POST /api/v0/files/upload?overwrite=true`; accidental Finder drag-overwrites of a `.docx` or `.xlsx` cannot be rolled back. |
| **Option V3: Move overwritten file to Trash** | Trash the replaced file before writing the new one. | **Rejected:** Every Word/Excel save would clutter Trash with dozens of copies. |

**Recommendation: Option V1** (excluding OS metadata files like `._*` and `.DS_Store`, and skipping files over
`versions.MaxStoreBytes` or on USB drives where `versions.Store` does not run). **Owner call** if Option V2 is
preferred.

### Events published on every mutation

Every mutating WebDAV method publishes the exact same `eventbus.Event` kinds that `internal/files` publishes, feeding
the SSE/WebSocket `/api/v0/events` stream, `internal/server/ingestion.go` (`file_index`, content FTS, music, books,
photo hashes/EXIF, thumbnail warming), `versions.Store.Watch`, `photos.EditStore.Watch`, `albums.Watch`, and
cross-instance `eventbus.PostgresRelay` (#2965):

| WebDAV method | Backend operation | Events published | Downstream effect |
| --- | --- | --- | --- |
| `PUT` (regular file) | Streamed `vfs.VFS.Write` + `BeforeOverwrite` + `GrantOwnerIfNeeded` | `EventUpload` (`Path: parentDir`, `DeviceSerial`) | Re-indexes file, updates FTS/music/books/photos/thumbnails, refreshes open clients |
| `PUT` (OS metadata: `._*`, `.DS_Store`, `desktop.ini`, `Thumbs.db`) | Streamed `vfs.VFS.Write` | **None** | Stored for Finder/Explorer round-trips without churning indexes or SSE |
| `MKCOL` | Check parent exists (`409` if missing) & target absent (`405` per RFC 4918 §9.3.1), `fsys.MkdirAll`, `GrantOwnerIfNeeded` | `EventNewFolder` (`Path: folderPath`, `DeviceSerial`) | Updates `file_index` and open folder views |
| `DELETE` | `files.DeleteFiles` (`vfs.Trasher` + `trash.FinishDelete`) | `EventDelete` (`Path`, `DeviceSerial`), `EventTrashChanged` (`DeviceSerial`), `EventAccessChanged` (if access rows moved) | Drops from indexes/albums/favorites/reading, updates Trash and open clients |
| `MOVE` | `files.MoveFile` (same-drive rename or cross-drive `moveBetween`, carries photo/reading/playlist/access rows, runs `BeforeOverwrite`) | `EventMove` (`Path: old`, `NewPath: new`, `DeviceSerial`), `EventAccessChanged` | Moves versions, photo edits, indexes, shares, and reading state atomically |
| `COPY` | Bounded `vfs.VFS.Copy` / `vfs.CopyBetween` + `GrantOwnerIfNeeded` | `EventUpload` (per copied file) / `EventNewFolder` (per copied dir) | Indexes copied files and refreshes clients |
| `PROPPATCH` (mtime, e.g. `Win32LastModifiedTime`) | `files.SetModifiedTime` (`vfs.TimeSetter`) | `EventUpload` (`Path: relPath`, `DeviceSerial`) | Updates `file_index` mtime and client sorting |
| `LOCK` (lock-null new empty file) | Empty `vfs.VFS.Write` + `GrantOwnerIfNeeded` | `EventUpload` (unless OS metadata) | Same as creating a 0-byte file |

*Event burst note:* `eventbus.queuedSubscriber` (`pkg/util/eventbus/types.go`) already coalesces duplicate events per
`(kind, serial, path)` up to `defaultMaxPending = 4096` and emits a single `EventResync` on overflow, so copying a
folder of 1,000 small files in Finder behaves no differently from uploading 1,000 files in the app. Suppressing events
for OS metadata files cuts Finder's `._*` traffic to zero.

## Decision 7: TLS, certificates, remote access, and local discovery

### Transport security rule

Basic Auth sends the app password on every request, so `/dav/` refuses cleartext traffic on any non-loopback network:

- **Accepted:**
  - Direct TLS (`c.Request.TLS != nil`) — covers LAN HTTPS on port 443 **and** remote access over `tailscaled` (which
    connects directly to Quark's TLS 1.3 port 443 listener on `origin/main`).
  - Reverse-proxy TLS (`X-Forwarded-Proto: https` **only** when `serverutil.IsTrustedProxy(c.RemoteIP())` is true,
    matching `internal/auth/routes.go:634` for container/Kubernetes deployments behind TLS-terminating ingress).
  - Loopback (`127.0.0.1`, `::1`) without TLS — strictly for local development (`make watch/backend`).
- **Refused:** Any plain HTTP request from a non-loopback peer receives **`403 Forbidden`** with a plain message
  ("Use the https:// address to connect") and **no `WWW-Authenticate` header**, so no client is ever prompted to send
  credentials in cleartext. Even if a client sends an `Authorization: Basic` header preemptively over plain HTTP, the
  middleware refuses with `403` before inspecting the credential.

### Client TLS behavior on the LAN and the Windows certificate call

Quark serves a self-signed ECDSA P-256 leaf certificate valid for 365 days, regenerated when expiring within 30 days or
when the hostname changes (`pkg/util/tlsutil/tlsutil.go`). The Quark app pins that certificate's SHA-256 on first use
(#2721). Native WebDAV clients behave very differently with it:

| Client | Behavior with Quark's self-signed certificate today |
| --- | --- |
| **macOS Finder** | Shows a one-time certificate trust prompt; user can click **Continue** and trust it in Keychain. **Works today.** |
| **Linux (GNOME Files / GVFS, KDE Dolphin / KIO, `davfs2`)** | Prompts once on first connect (or trusts the cert placed in `/etc/davfs2/certs/`). **Works today.** |
| **Android file apps (Material Files, Solid Explorer, MiXplorer, DAVx5)** | Material Files, Solid Explorer, MiXplorer, and DAVx5 (`cert4android`) prompt once to accept a self-signed certificate and pin it. **Works today.** |
| **Windows File Explorer (`WebClient`)** | **Fails silently with no prompt.** Requires the certificate (or its signing CA) in the PC's **Trusted Root Certification Authorities** store (an Administrator step). Furthermore, because Quark's leaf cert rotates every 365 days and on hostname changes, importing today's leaf cert breaks every year. Separately, Microsoft has deprecated the `WebClient` service (it still ships in Windows 11 today, but its status must be verified before Windows work begins). |

**Owner call — Windows certificate strategy:**

| Option | Effort | For | Against |
| --- | --- | --- | --- |
| **A.** Document importing today's self-signed leaf into Windows Trusted Root | Docs only | No code changes | Admin step on Windows repeated every year and on every hostname change; brittle for non-technical users. |
| **B.** Generate a long-lived, **name-constrained per-Quark root CA** once in `pkg/util/tlsutil/`, signing the yearly leaf cert; update app pinning (#2721) to pin the root CA | Medium-high (`tlsutil` + app pinning migration + Windows import docs) | Import once per Windows PC, survives yearly leaf rotations; X.509 `NameConstraints` restricts the CA strictly to the Quark's own hostnames/`.local`/private IPs so it can never sign for any public site. | Still requires one-time Windows Admin import; changes app TLS pinning and deserves its own review. |
| **C.** Publicly trusted CA cert per Quark (hosted per-device DNS + ACME `DNS-01`) | High (hosted infrastructure) | Zero certificate prompts on every OS including Windows. | Requires hosted project infrastructure; out of scope for #3619. |
| **D.** Ship macOS, Linux, and Android first; hold Windows for Option B | None now | Delivers working network drives quickly without a broken yearly Windows workflow. | Windows users wait for Ticket 9. |

**Recommendation: Option D, then Option B (Ticket 9).** Ship macOS, Linux, and Android in the first release where
self-signed TLS works out of the box; follow immediately with Ticket 9 (name-constrained per-Quark root CA + app
pinning migration) to enable Windows cleanly with a one-time import.

### Remote access path

On `origin/main`, remote access (`internal/settings/remote.go`) drives the host's `tailscaled` daemon over LocalAPI
using kernel WireGuard, and `tailnetURL` (`internal/settings/remote.go:1207`) points peers straight at Quark's **HTTPS
port 443** listener (`https://<tailnet-ip>:443`, `https://<magicdns-name>`, or the admin's tailnet-only custom domain
CNAME from `docs/custom-domain.md`), negotiating TLS 1.3 (`X25519MLKEM768`, #5245) inside WireGuard:

- **No new listener, no public internet exposure, no router port forwarding.** WebDAV away from home works exclusively
  over the household's existing private remote-access connection.
- **No port-80 proxy or custom transport header.** Unlike the older pre-`tailscaled` draft in #3700, remote traffic
  already arrives over TLS directly on port 443 with the real tailnet peer IP on the socket, so `c.Request.TLS != nil`
  and `LoginGuard` work identically on LAN and away from home.
- **What clients need away from home:** The laptop or Android phone must be connected to the household's remote-access
  network (just as the Quark app is) and point its WebDAV client at the Quark's remote `https://` address (or custom
  domain). Once Option B's per-Quark root CA is trusted (or a user supplies `--tls-cert` with a public cert for their
  domain), Windows remote mounts work over HTTPS too without ever touching `BasicAuthLevel`.
- **User-facing copy:** Always say **"remote access"** (never name the underlying vendor), and label remote mounting as
  **"coming soon"** in Settings until remote access is confirmed for friends and family (quark-project #74).

### Local discovery (mDNS / DNS-SD)

`nix/modules/appliance.nix:128` already configures Avahi with `services.avahi.settings.publish.disable-user-service-publishing = false` alongside the static `_quark._tcp` service file. That lets the unprivileged `quark` backend
publish and unpublish a `_webdavs._tcp` service record (port `443`, TXT `path=/dav/files/`) dynamically over D-Bus
(`org.freedesktop.Avahi.Server.EntryGroupNew` -> `AddService`) **only when `networkDriveEnabled` is turned on** —
following `AGENTS.md` ("OS image changes are a last resort") with zero NixOS image edits and mirroring how
`internal/system/hostname_platform_linux.go` already talks to `org.freedesktop.Avahi`.

Honest expectations per OS (to verify in testing, never over-promised):

- **GNOME Files and KDE Dolphin** browse `_webdavs._tcp` via Avahi and list Quark under Network automatically.
- **macOS Finder** browses SMB/AFP in its sidebar, not `_webdavs._tcp`; users connect via **Go → Connect to Server**
  using the address from Settings.
- **Windows File Explorer** and **Android file apps** do not browse `_webdavs._tcp`; users paste the address from
  Settings.

## How a non-technical person mounts Quark (in plain words)

The Settings card (**Settings → Network drive**) and user help pages use everyday language — no "WebDAV", "RFC",
"Basic Auth", or vendor names in the instructions people follow.

### Step 1: Turn it on and get a device password (in Quark)

1. *(One time, household admin only)* Open **Settings → Network drive** and turn **Network drive** on.
2. Open **Settings → Network drive** on your own account.
3. Tap **New device password**, type a name you will recognize (like *"Kitchen Mac"* or *"My Phone"*), choose **Can
   view and change files** (or **View only**), and confirm with your Quark password.
4. Quark shows a one-time password like `k7mq-9xpt-4wvn-8rjb-2hcf` with a **Copy** button. Keep this screen open (you
   will not be able to view the password again after you close it).
5. Note your **username** and the **Server address** shown on the same card (for example
   `https://quark.local/dav/files/`, or `https://quark.local/dav/files/users/alex/` if you only want your personal
   folder).

### Step 2: Connect your device

#### On a Mac (Finder)

1. Make sure your Mac is on the home Wi-Fi.
2. Open **Finder**, click **Go** in the top menu bar, and choose **Connect to Server…** (or press **⌘K**).
3. Paste the **Server address** from Quark and click **Connect**.
4. The first time you connect, your Mac asks whether to trust your Quark's certificate — click **Continue** so it
   remembers your Quark.
5. Choose **Registered User**, enter your Quark **username** and the **device password** from Step 1, check **Remember
   this password in my keychain**, and click **Connect**.
6. Your Quark files appear in Finder just like a USB drive.

#### On an Android phone or tablet

Android's built-in Files app does not connect to network drives on its own, so install a free open-source file app such
as **Material Files** (or **DAVx5** if you want Quark to appear inside every app's file picker):

1. Connect your phone to the home Wi-Fi and open **Material Files**.
2. Open the left menu, tap **Add storage**, and choose **WebDAV server**.
3. Paste your Quark's **Server address** (making sure **HTTPS** is selected), enter your Quark **username** and the
   **device password** from Step 1, and tap **Save**.
4. When prompted to trust your Quark's certificate the first time, tap **Trust**.
5. Tap the new entry in the menu to browse, open, and save your Quark files.

#### On Linux (GNOME Files / KDE Dolphin)

1. Open **Files** (GNOME) and click **Other Locations** (or click the location bar in **Dolphin**).
2. Either click your Quark if it appears under **Networks**, or paste the address from Quark replacing `https://` with
   `davs://` (for example `davs://quark.local/dav/files/`).
3. Accept your Quark's certificate on the first prompt, enter your Quark **username** and the **device password** from
   Step 1, and choose **Remember forever**.

#### On Windows (File Explorer — once Windows certificate support ships in Ticket 9)

1. Follow the one-time **Trust this Quark on Windows** step in the Settings card (installs your Quark's private
   certificate on this PC so Windows trusts it).
2. Open **File Explorer**, click **This PC**, click **Map network drive**, pick a drive letter (such as `Q:`), paste
   the **Server address** from Quark, check **Connect using different credentials**, and click **Finish**.
3. Enter your Quark **username** and the **device password** from Step 1, and check **Remember my credentials**.
4. *Note:* Windows limits network-drive downloads to 50 MB by default. For larger files, use the Quark app (or follow
   the optional Windows file-size setting linked in the Settings card).

### Step 3: If a device is lost, sold, or no longer yours

Open **Settings → Network drive**, find that device's name in the list, and tap **Revoke**. That computer or phone
loses access immediately — your Quark password and all your other devices keep working untouched.

## Threat model

| Threat | Mitigation |
| --- | --- |
| Credential guessing on LAN or remote access | 100-bit random app passwords; shared persistent PostgreSQL `LoginGuard` lockouts (per pair, IP, and account) with exponential backoff and fail2ban-ready `sign-in failed` log line. |
| Lost or stolen laptop/phone with saved mount | Revoke that single app password in Settings; it never reaches `/api/v0/*`, settings, chat, or the vault, and can be created `read`-only. |
| Browser CSRF driving `/dav/` with the user's cookie | `/dav/` ignores cookies and Bearer tokens and sends no CORS headers. |
| Account without Files app grant tries to mount | `/dav/` enforces `authutil.HasAnyApp(..., authutil.AppFiles)` (#4115) on every request. |
| Household member probes or reads another's files | `accessutil.Access.Check` on every path (`404` for unreadable, never `403`), `VisibleChildren` on `PROPFIND`, `IsHomeRoot`/`IsGroupRoot` protected. |
| Mount bypasses locked private photos (#3499) | `/dav/` loads locked `visibilityutil.View` and enforces `view.Servable` (`404` on private photos). |
| Vault data exposed over WebDAV | Vault is PostgreSQL ciphertext, not a VFS namespace; `/dav/` resolves only `vfs.FilesNamespace(serial)`. |
| Path traversal, encoded dots, or symlink escape | `accessutil.Canonical`, VFS escape guard (`ErrPermissionDenied`), and `Access.Check` symlink resolution. |
| Lock token hijacking or user-info leak | Lock tokens are scoped to the creating `userID`; `lockdiscovery` strips `<D:owner>` XML for other users. |
| Revoked laptop locks its owner out of the Quark app | Revoked app passwords remain hashed for 90 days and answer `401` without incrementing `LoginGuard`. |
| Cleartext credential sniffing | HTTPS required (`c.Request.TLS != nil` or trusted proxy `X-Forwarded-Proto: https`) except loopback dev; plain HTTP gets `403` with no `WWW-Authenticate` challenge. |
| Resource exhaustion (memory, disk, CPU) | `Depth: infinity` refused (`403`), XML bodies capped at 1 MiB, locks capped at 1,000/user & 10 m TTL, `COPY` bounded (10,000 entries / depth 64), `FreeSpace` -> `507` before `PUT`, all file I/O streamed. |
| Half-written file on dropped upload or power cut | `storageutil.WriteFileAtomic` (`fsync` + atomic rename + deferred temp cleanup) + 24 h orphan `.vfs-write-*` reaper. |
| Internet exposure | No new listener, no public port; remote access rides existing private `tailscaled` WireGuard + TLS 1.3 listener. |

*Out of scope (stated plainly):* A computer that is already compromised while signed into an active mount can read (and
with `read-write`, modify or trash) whatever that mount can reach. That is why `read`-only app passwords and
per-device revocation exist.

## Test plan

All automated tests run under `make test/unit/backend` and `make test/integration/backend` with no internet access and
no root privileges:

- **Unit (`pkg/util/storageutil`):** `IsOSMetadataName` matches `._*`, `.DS_Store`, `desktop.ini`, `Thumbs.db`
  (case-insensitive) and does not hide user dotfiles like `.env` or `.gitignore`.
- **Unit (`pkg/util/authutil`):** App password create (shown once, stored hashed), authenticate (dashes/case ignored,
  constant-time), wrong user/secret rejection, 90-day revoked-hash recognition without `LoginGuard` penalty, `last_used`
  throttling, max-25 cap, bulk revocation on recover/disable/delete, survival across password change.
- **Unit (`internal/dav`):** `FileSystem` adapter over `vfstest.LocalVFS` / `MemVFS`: access filtering, `404` vs `403`,
  `IsHomeRoot`/`IsGroupRoot`, `visibilityutil` private-photo hiding, internal path hiding, OS metadata suppression,
  case-collision `409` via `storageutil.FoldName`, NFC lookup fallback, `COPY` depth/entry bounds, and `LockManager`
  per-user token isolation, stripped `owner` XML, 10 m cap, and 1,000-lock cap.
- **Integration (`internal/dav/dav_integration_test.go`):** Real Gin engine on `httptest.NewTLSServer` + real
  `StorageServiceVFS` + PostgreSQL test DB, driven with standard `net/http` WebDAV requests (zero extra test
  dependencies):
  - App-password sign-in, refusal of auth key / session cookie / Bearer token, refusal when `AppFiles` grant is absent,
    immediate revocation, shared `LoginGuard` `429` + `Retry-After` (counted against `/api/v0/auth/login`), revoked
    password excluded from `LoginGuard`.
  - Per-user isolation (including guessed/encoded paths and symlinks), household sharing at `read`/`write`/`owner`,
    private photo `404`, vault unreachable, `DELETE` -> trash -> app trash restore, `MOVE` carrying shares and
    triggering `EventMove`, `EventUpload`/`EventNewFolder`/`EventDelete`/`EventTrashChanged` published (and suppressed
    for `._*` / `.DS_Store`).
  - `LOCK`/`UNLOCK` (`423` for second user, cross-user token rejected, lock-null creation, expiry).
  - Multi-gigabyte streamed `PUT` with `runtime.MemStats` heap bound asserted (like #1705), mid-`PUT` dropped
    connection leaving no target and no `.vfs-write-*` temp, `507` on insufficient space, `400` on `PUT` with
    `Content-Range`, `If-Match`/`If-None-Match`, range `GET`, `403` on `Depth: infinity`, plain HTTP `403` with no
    `WWW-Authenticate`, `read`-only scope, and `404` when `networkDriveEnabled` is off.
- **Compliance & real-client matrix:** Run the `litmus` WebDAV compliance suite against a dev server (documented
  release step; CI inclusion is an Owner call), plus a recorded manual matrix per release touching `/dav/`: macOS
  Finder (mount, copy, rename, delete, Office/TextEdit save, Finder tags), GNOME Files & KDE Dolphin (`davs://`, Avahi
  network listing), `davfs2` (`cp`, `rsync --inplace`, `vim`), Android Material Files & DAVx5 (browse, edit, SAF save,
  cert trust), and Windows Explorer once Ticket 9 lands.

## Follow-up build tickets

Ordered in landing order so every pull request is small, testable, and independently reviewable; all attach to epic
#3619 once the owner approves this design.

1. **`storage: hide OS metadata files from Quark listings, indexes, and search`** — **Size: S.**
   *Waits for: nothing.*
   Add `storageutil.IsOSMetadataName` in `pkg/util/storageutil/os_metadata.go` (matching `._*`, `.DS_Store`,
   `desktop.ini`, `Thumbs.db`) and filter those names in Files listings, recent files, `indexutil.FileIndex`,
   `searchutil`, thumbnails, and photo/book/music extractors (`internal/files/`, `pkg/util/indexutil/`,
   `pkg/util/searchutil/`, `internal/photos/`, `internal/books/`, `internal/music/`). Useful immediately for USB
   drives too.
   **Difficulty: standard (one shared predicate wired across several well-known listing and index call sites).**

2. **`auth: per-device app passwords (PostgreSQL schema, service, and API)`** — **Size: M.**
   *Waits for: nothing (can run in parallel with Ticket 1).*
   Add the next PostgreSQL migration pair in `internal/db/migrations/` for `app_passwords`, queries in
   `sql/queries/app_passwords.sql`, regenerated `internal/db/`, `pkg/util/authutil/app_passwords.go` (100-bit
   Crockford-grouped secret, `sha256:` hash, constant-time verify, 1/min `last_used_at` throttle, 90-day revoked-hash
   grace, 25-active cap, bulk revoke in `Recover`/`DisableUser`/`DeleteUser`, 90-day maintenance prune in
   `internal/server/server.go`), and `/api/v0/auth/app-passwords` (`GET`, `POST` with auth-key re-check, `DELETE
   /{id}`) in `internal/auth/app_passwords.go` with Huma OpenAPI specs.
   **Difficulty: hard (new credential lifecycle, constant-time verification, and lockout interplay).**

3. **`settings: Network drive toggle and app-password Settings card (backend + Flutter)`** — **Size: M.**
   *Waits for: Ticket 2 (stacked backend + frontend PRs per `AGENTS.md`).*
   Add `networkDriveEnabled` (default `false`) in `pkg/util/settingsutil/`, admin `PUT /api/v0/settings/network-drive`
   in `internal/settings/` (publishing `EventPublicSettingsChanged`), and WebDAV readiness check in
   `pkg/util/doctorutil/` / `internal/system/doctor.go`. On Flutter, add `lib/services/app_password_service.dart`,
   `lib/controllers/network_drive_controller.dart`, reusable Settings card/dialog widgets in
   `packages/quark_widgets/lib/src/settings/` (with tests and gallery entries), wiring in `lib/widgets/settings/`
   showing per-OS addresses (internal + attached USB drives + home shortcut), copy buttons, device password list,
   one-time password reveal, and plain-language setup steps, plus new `JN-ST-` journeys (`JN-ST-019` stays retired).
   **Difficulty: standard (settings toggle, doctor check, and decoupled Settings card matching existing patterns).**

4. **`dav: VFS-backed WebDAV filesystem, streaming write handlers, and per-user locks`** — **Size: L.**
   *Waits for: Tickets 1 and 2.*
   Create `internal/dav/` core logic: `fs.go` (`webdav.FileSystem` over `pkg/vfs`, `accessutil`, `visibilityutil`,
   `IsInternalName`), `names.go` (NFC normalization, `storageutil.FoldName` case-collision guard, OS metadata
   suppression), `handlers.go` (streamed `GET`/`HEAD` via `http.ServeContent`, atomic streamed `PUT` with
   `vfs.SpaceReporter.FreeSpace` -> `507`, `If-Match`/`If-None-Match`, `Content-Range` -> `400`, overwrite versioning
   hook, `MKCOL` strict `409`/`405`, `DELETE` via `files.DeleteFiles`, `MOVE` via `files.MoveFile`, bounded `COPY`,
   `PROPPATCH` mtime via `files.SetModifiedTime`), and `locks.go` (per-user `LockManager` wrapping `webdav.NewMemLS`,
   10 m timeout cap, 1,000/user cap, stripped `owner` XML). Full unit tests.
   **Difficulty: hard (permission/visibility mapping, atomic streaming write semantics, and RFC 4918 edge cases).**

5. **`dav: /dav/ endpoint, auth/transport middleware, and full integration suite`** — **Size: L.**
   *Waits for: Tickets 3 and 4.*
   Wire `internal/dav/routes.go` and `internal/dav/middleware.go` (HTTPS/trusted-proxy/loopback enforcement with `403`
   and no `WWW-Authenticate` on plain HTTP, app-password Basic auth, persistent `LoginGuard`, 90-day revoked grace,
   `authutil.AppFiles` grant check, no cookies/Bearer/CORS, `networkDriveEnabled` gate returning `404` when off,
   `Depth: infinity` -> `403`, 1 MiB XML body cap), add `DAVLocks` to `internal/server/deps.go`, mount
   `dav.Register(engine, ...)` in `internal/server/routes.go`, and land the full integration suite
   (`internal/dav/dav_integration_test.go`) including streamed multi-GiB heap assertions and dropped-connection checks.
   **Difficulty: hard (security boundary and end-to-end streaming/isolation verification).**

6. **`system: dynamic _webdavs._tcp Avahi discovery over D-Bus`** — **Size: S.** *(Shipped in #5501:
   `internal/system/avahi_webdav.go`, `avahi_webdav_linux.go`, and `avahi_webdav_other.go`, wired into
   `internal/webdav`, `internal/settings`, `internal/system`, and `internal/server`.)*
   *Waits for: Ticket 5.*
   Add `internal/system/avahi_webdav_linux.go` and `_other.go` publishing `_webdavs._tcp` (port `443`,
   `TXT path=/dav/files/`) via `org.freedesktop.Avahi.Server.EntryGroupNew` only while `networkDriveEnabled` is true
   (no-op in multi-instance mode and on non-Linux hosts), with unit tests using a fake D-Bus transport.
   **Difficulty: mechanical (follows the existing `org.freedesktop.Avahi` D-Bus pattern in `internal/system/`).**

7. **`security: WebDAV end-to-end security review`** — **Size: M.**
   *Waits for: Tickets 2, 4, 5, and 6 (required before offering the switch to users).*
   Dedicated audit of app passwords, `LoginGuard` lockout behavior, `AppFiles` grant, `accessutil` + `visibilityutil`
   + vault isolation, path traversal/symlinks, lock token isolation, TLS enforcement, and remote-access behavior; file
   blocking tickets for any findings.
   **Difficulty: hard (careful cross-package security review).**

8. **`docs: WebDAV compliance checklist (litmus + clients) and plain-language user guides`** — **Size: M.** *(Shipped
   in #5501: [`docs/architecture/webdav.md`](../architecture/webdav.md), indexed from
   [`docs/architecture/README.md`](../architecture/README.md).)*
   *Waits for: Tickets 5 and 7.*
   Promote finalized architecture notes to `docs/architecture/webdav.md` with the `litmus` compliance runbook and
   manual client verification matrix (macOS, Linux, Android, Windows), plus plain-language setup and revocation guides
   for users.
   **Difficulty: standard (documentation and compliance verification across client platforms).**

9. **`tls: name-constrained per-Quark root CA and Windows File Explorer support`** *(only if Owner Call 4 chooses
   Option D then B)* — **Size: L.**
   *Waits for: Ticket 5 (and verification of Windows `WebClient` status).*
   Generate a long-lived, name-constrained per-Quark root CA in `pkg/util/tlsutil/` signing the yearly leaf cert,
   migrate Flutter certificate pinning (#2721) to pin the root CA cleanly on existing installs, document the one-time
   Windows certificate import and 50 MB `FileSizeLimitInBytes` note, and enable Windows instructions in the Settings
   card.
   **Difficulty: hard (TLS PKI name constraints and backward-compatible mobile certificate-pinning migration).**

## Open questions for the owner

1. **Library & zero-dependency approach:** Confirm using `golang.org/x/net/webdav` (already a direct dependency in
   `go.mod` at `v0.65.0`) for XML/`PROPFIND`/`PROPPATCH`/`OPTIONS`/`LOCK`/`UNLOCK` with Quark's own handlers for
   `GET`/`HEAD`/`PUT`/`DELETE`/`MKCOL`/`MOVE`/`COPY` (and standard `net/http` in tests, adding zero new modules), or
   prefer `github.com/emersion/go-webdav` or a hand-written implementation.
2. **App password model & admin visibility:** Confirm per-device app passwords (`read` / `read-write`), 90-day
   revoked-hash grace (so stale mounts don't trigger `LoginGuard`), bypassing interactive TOTP (gated by auth-key
   creation), surviving password changes, and never being valid on `/api/v0/*`. Also confirm whether an **admin's**
   app password should see **All files** (matching the Files app) or be restricted to their own home + shares unless
   explicitly opted in.
3. **Default off & rollout gate:** Confirm `networkDriveEnabled` in `settingsutil.Store` starts **off** on every Quark
   (answering `404` on `/dav/` when off) and remains off until Ticket 7's security review closes — or should it default
   on once it leaves initial rollout?
4. **Windows certificate strategy:** Confirm **Option D then B** (ship macOS, Linux, and Android first; add a
   name-constrained per-Quark root CA + app pinning migration in Ticket 9 for Windows), vs Option A (document yearly
   leaf import now) or Option C (wait for a hosted public CA service).
5. **Overwrite versioning:** Confirm **Option V1** (auto-snapshot overwritten regular files under `MaxStoreBytes` on
   WebDAV `PUT`/`MOVE` with 10-minute `AutoSnapshotInterval` pacing), vs **Option V2** (keep today's `.qdoc`/`.qsheet`/
   `.qslide`-only versioning) or Option V3 (trash overwritten files).
6. **Compliance tests in CI:** Confirm whether `litmus` (and later a `davfs2` mount smoke test) should run in GitHub
   Actions CI or remain a documented manual release step.

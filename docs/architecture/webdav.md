# Network drive (WebDAV)

<!-- cspell:ignore webdavs davs davfs GVFS PROPFIND PROPPATCH MKCOL AppleDouble NFD NFC FileSizeLimitInBytes BasicAuthLevel lockdiscovery activelock locktoken lockroot multistatus propstat litmus copymove inplace HKLM MiXplorer DAVx5 cert4android Crockford MagicDNS ETager ContentTyper DeadPropsHolder xwebdav ENOSPC Unspec godbus hostnamed -->

Quark serves RFC 4918 WebDAV (Class 1 and 2) plus RFC 4331 quota properties in process on its existing HTTPS listener
at `/dav/` (`internal/webdav/`, epic #3619). Household members mount their files directly from desktop and mobile file
managers with the same per-account permissions, locked private photo hiding, trash recovery, version snapshots, and
live event propagation as the Quark Files app.

## Mount topology & method split

WebDAV is mounted directly on `*gin.Engine` outside `/api/v1` (`webdav.Register` in
[`internal/webdav/routes.go`](../../internal/webdav/routes.go)) with its own dedicated middleware chain so
`requireAuth` carries zero `/dav` carve-outs:

- `https://<quark>/dav/files/` — internal drive (`vfs.FilesNamespace("")`).
- `https://<quark>/dav/files/users/<username>/` — direct mount shortcut to the caller's own home folder.
- `https://<quark>/dav/drives/<serial>/` — each attached managed USB drive (`vfs.FilesNamespace(serial)`), kept under
  its own mount URL so unplugging a USB drive never strands a broken subfolder inside the internal mount.
- `/dav/` and `/dav/drives/` — read-only discovery collections answering `OPTIONS` and `PROPFIND` (`Depth: 0` or `1`).
- `GET /api/v1/webdav/info` ([`internal/webdav/info.go`](../../internal/webdav/info.go), gated by `authutil.AppFiles`) —
  returns `enabled`, the caller's `username`, `filesPath`, `homePath`, attached USB `drives`, `dav:read` and
  `dav:read-write` scope names, and copyable `https://` LAN `.local`, LAN IP, and remote-access origins for Settings.

`golang.org/x/net/webdav` is used strictly for RFC 4918 XML marshaling, `OPTIONS`, `PROPFIND`, `PROPPATCH`, `LOCK`, and
`UNLOCK` behind Quark's access, depth, and body-size guards. Quark owns every method that reads or mutates file data
(`GET`, `HEAD`, `PUT`, `DELETE`, `MKCOL`, `MOVE`, `COPY`) in [`internal/webdav/handlers.go`](../../internal/webdav/handlers.go):

```mermaid
flowchart TB
    client(["OS / mobile WebDAV client<br/>HTTPS + HTTP Basic device password"])
    mw["internal/webdav/middleware.go<br/>1. networkDriveEnabled gate (404 when off)<br/>2. TLS / trusted-proxy / loopback check (403, no WWW-Authenticate)<br/>3. Persistent LoginGuard check (429 + Retry-After)<br/>4. device_passwords verify (dav:read / dav:read-write, 90-day revoked grace)<br/>5. Active account + authutil.AppFiles grant + write-scope check<br/>6. PROPFIND Depth: infinity refusal (403) + 1 MiB XML body cap<br/>7. Load accessutil.Access + locked visibilityutil.View"]
    dispatch{"handlers.go dispatch"}
    quark["Quark streaming handlers<br/>GET/HEAD -> http.ServeContent(vfs.File)<br/>PUT -> quotaGuardReader + vfs.VFS.Write + BeforeSave<br/>MKCOL -> strict 409/405 + fsys.MkdirAll<br/>DELETE -> files.DeleteFiles (vfs.Trasher)<br/>MOVE -> files.MoveFile<br/>COPY -> bounded vfs.Copy / vfs.CopyBetween"]
    xnet["golang.org/x/net/webdav<br/>OPTIONS · PROPFIND · PROPPATCH · LOCK · UNLOCK<br/>davFS (fs.go) + per-user LockManager (locks.go)"]
    vfs["pkg/vfs + internal/files + eventbus"]

    client --> mw --> dispatch
    dispatch -- "GET · HEAD · PUT · MKCOL · DELETE · MOVE · COPY" --> quark
    dispatch -- "OPTIONS · PROPFIND · PROPPATCH · LOCK · UNLOCK" --> xnet
    quark --> vfs
    xnet --> vfs
```

## Authentication, lockouts, and transport boundary

Native OS WebDAV mounts speak HTTP Basic authentication and cannot hold `SameSite=Strict` cookies or run client-side
Argon2id auth-key derivation (#2687). `/dav/` enforces five layers in
[`internal/webdav/middleware.go`](../../internal/webdav/middleware.go) and
[`internal/webdav/credentials.go`](../../internal/webdav/credentials.go):

1. **Off by default:** Controlled by `networkDriveEnabled` in `settingsutil.Store` (`PUT /api/v1/settings/network-drive`,
   admin-only). While false, every `/dav/` request answers `404 Not Found` before inspecting headers.
2. **TLS or loopback only:** Non-loopback plain HTTP requests are refused with `403 Forbidden` (`{"error": "Use the
   https:// address to connect"}`) and **no `WWW-Authenticate` header**, so clients are never prompted to transmit
   credentials in cleartext. Direct TLS (`c.Request.TLS != nil`, including remote access over `tailscaled` TLS 1.3 on
   port 443), `X-Forwarded-Proto: https` from `serverutil.IsTrustedProxy`, and loopback (`127.0.0.1` / `::1` for local
   dev and `litmus`) are accepted.
3. **Scoped per-device passwords (`device_passwords`, #4921 / #5438):** Users mint 20-character Crockford Base32
   (~100-bit) device passwords (`POST /api/v1/auth/device-passwords`, re-confirmed with the account's auth key) scoped
   to `dav:read` or `dav:read-write`, stored salted and SHA-256 hashed in PostgreSQL and compared in constant time.
   `/dav/` ignores session cookies, Bearer tokens, query tokens, Argon2id auth keys, and device passwords issued for
   other protocols (`books:opds`, `books:koreader`, `music:subsonic`), and strips all CORS response headers.
   `dav:read` credentials receive `403 Forbidden` on `PUT`, `DELETE`, `MKCOL`, `MOVE`, `COPY`, `PROPPATCH`, `LOCK`,
   and `UNLOCK`.
4. **Shared persistent `LoginGuard` & 90-day revoked grace:** Guesses share the PostgreSQL-backed `LoginGuard` with
   `/api/v1/auth/login` (`429 Too Many Requests` with `Retry-After` and the fail2ban-compatible `sign-in failed` log
   line). Revoked `device_passwords` rows remain in PostgreSQL for 90 days (`DevicePasswordRevokedGrace`, swept daily
   by `device-password-purge`) and return `AuthRevoked` -> `401 Unauthorized` **without** calling
   `LoginGuard.RecordFailure`, preventing a sleeping laptop or phone with cached credentials from locking its owner out
   of the Quark app.
5. **Active account & `AppFiles` grant (#4115):** Every request verifies `user.Status == "active"` and
   `authutil.HasAnyApp(..., authutil.AppFiles)`.

## Filesystem isolation, streaming, locking, and quota

- **Access & visibility (`accessutil` + `visibilityutil`):** Unreadable paths return `404 Not Found` (never `403`) so
  members cannot probe another user's paths; read-only paths return `403` on writes. Directory `PROPFIND` and `COPY`
  filter entries through `accessutil.VisibleChildren`. `users`, `groups`, `users/<name>`, and `groups/<name>` are
  protected from `DELETE` and `MOVE` (`isProtectedRoot`, JN-FB-037). Because WebDAV has no interactive unlock session,
  `visibilityutil.Load(..., Unlocked: false)` keeps the caller's private photos locked (`404` and omitted from
  listings). Vault items live as PostgreSQL ciphertext in `internal/vault/`, never a VFS namespace, so they are
  structurally unreachable. Segments matching `storageutil.IsInternalName` (`.trash`, `.quark-versions`,
  `.vfs-write-*`, etc.) are hidden and return `404`.
- **Naming & OS metadata sidecars:** Incoming write paths are validated in [`internal/webdav/names.go`](../../internal/webdav/names.go),
  normalized to Unicode NFC (`golang.org/x/text/unicode/norm`), and checked for case-folded sibling collisions via
  `storageutil.FoldName` (`409 Conflict` on collision; same-entry case-only renames allowed). Read lookups fall back to
  NFC when an NFD macOS path misses on disk. Desktop sidecars matching `storageutil.IsOSMetadataName` (`._*`,
  `.DS_Store`, `desktop.ini`, `Thumbs.db`) are stored on disk so Finder tags and Explorer folders round-trip cleanly,
  suppress `eventbus` upload/delete churn, and are skipped across Files listings, search, and media extractors.
- **Zero-buffering streaming & safety bounds:**
  - `GET` and `HEAD` pass `vfs.File` straight to `http.ServeContent` with strong ETags and `Accept-Ranges: bytes`.
  - `PUT` refuses `Content-Range` with `400 Bad Request`, checks `If-Match` / `If-None-Match` (`412`), snapshots
    non-empty overwrites on the internal drive via `FileVersions.BeforeSave` (`AllFiles: true`, excluding OS metadata),
    and streams `r.Body` through `quotaGuardReader` directly into `vfs.VFS.Write` (`storageutil.WriteFileAtomic`:
    temp `.vfs-write-*` + `fsync` + atomic rename + directory `fsync`). Dropped connections discard the temp file.
  - `DELETE` always moves items (including OS metadata sidecars) into Quark's trash via `files.DeleteFiles` /
    `vfs.Trasher`, releasing locks in the deleted subtree.
  - `MOVE` delegates to `files.MoveFile` (preserving shares and media rows within or across drives); `COPY` streams
    via `vfs.VFS.Copy` / `vfs.CopyBetween` bounded to `maxCopyEntries = 10,000` and `maxCopyDepth = 64`.
  - `PROPFIND` refuses omitted or `infinity` `Depth` with `403 Forbidden` (`<D:propfind-finite-depth/>`), and XML
    request bodies (`PROPFIND`, `PROPPATCH`, `LOCK`) are capped at `1 MiB`.
- **Per-user Class 2 locks ([`internal/webdav/locks.go`](../../internal/webdav/locks.go)):** `LockManager` wraps
  `webdav.NewMemLS` with drive-prefixed lock paths (`/_internal/...`, `/_drive_<serial>/...`), binds every lock token
  to the creating `userID` (cross-user token use fails confirmation/refresh/unlock without leaking existence), strips
  `<D:owner>` and `<D:locktoken>` from `DAV:lockdiscovery` when viewed by other users, caps timeouts at `10m`
  (`MaxLockDuration`) and active locks at `1,000` per user (`MaxLocksPerUser`), and supports lock-null file creation
  and one-sided `MOVE` lock confirmation. A write checks the locks on every path it changes, whatever resource its
  `If` header is tagged with, and is a `423` when an active lock on the path or on anything beneath it is not
  satisfied by a submitted lock token.
  `COPY` changes nothing at its source, so it neither checks nor releases locks there.
- **RFC 4331 quota & 64 MiB internal margin ([`internal/webdav/quota.go`](../../internal/webdav/quota.go)):**
  `PROPFIND` serves protected `DAV:quota-available-bytes` and `DAV:quota-used-bytes`. Writes to the internal drive
  reserve `64 MiB` (`internalDriveFreeMarginBytes`) so PostgreSQL and WAL never wedge; uploads exceeding available
  space fail upfront (`Content-Length` / `X-Expected-Entity-Length`) or mid-stream (`quotaGuardReader` / `ENOSPC`)
  with `507 Insufficient Storage`.

## Dynamic `_webdavs._tcp` Avahi discovery on Linux

On NixOS appliances, `nix/modules/appliance.nix` runs `avahi-daemon` with static `_quark._tcp` and
`disable-user-service-publishing = false`. Rather than advertising a static WebDAV record when the feature is off,
[`internal/system/avahi_webdav.go`](../../internal/system/avahi_webdav.go) and
[`internal/system/avahi_webdav_linux.go`](../../internal/system/avahi_webdav_linux.go) publish `_webdavs._tcp`
dynamically over system D-Bus (#5501):

- **Published record:** `org.freedesktop.Avahi.Server.EntryGroupNew` -> `org.freedesktop.Avahi.EntryGroup.AddService`
  (`interface = -1`, `protocol = -1`, `flags = 0`, `name = "Quark on <host>"`, `type = "_webdavs._tcp"`,
  `port = <httpsPort>`, `TXT = ["path=/dav/files/"]`) -> `Commit`, using `dbus.FlagNoAutoStart` on a dedicated private
  D-Bus connection.
- **Lifecycle:** Synced at startup in `webdav.Register` from `settingsutil.Store.GetNetworkDriveEnabled()`, toggled
  live by `PUT /api/v1/settings/network-drive`, refreshed on `PUT /api/v1/hostname` (`WebDAVAdvertiser.Refresh`), and
  withdrawn immediately (`EntryGroup.Reset` + `Free` + connection `Close` within a 3-second timeout) when an admin
  turns Network drive off or when `server.StartServer` shuts down.
- **Guards & degradation:** Clean no-op on non-Linux builds (`avahi_webdav_other.go`), in multi-instance mode
  (`NoopWebDAVAdvertiser`), and whenever TLS is inactive (`TLSPort <= 0`, such as `make watch/backend` plain HTTP).
  Name collisions retry with `org.freedesktop.Avahi.Server.GetAlternativeServiceName`, and missing/stopped Avahi or
  D-Bus degrades quietly without failing startup or settings updates.

## OS client matrix

| Client / platform | Local `_webdavs._tcp` browse | Self-signed TLS behavior | Required settings & known client constraints |
| --- | --- | --- | --- |
| **macOS Finder** (**Go → Connect to Server…**, `https://<quark>/dav/files/`) | No (Finder browses SMB/AFP only; paste URL from Settings) | Prompts once on first connect; user clicks **Continue** to trust in Keychain | Requires Class 2 `DAV: 1, 2` (`LOCK`/`UNLOCK`) for read-write mounts (supported). Writes `._*` AppleDouble and `.DS_Store` sidecars (stored silently without `eventbus` churn). |
| **Linux — GNOME Files (GVFS) & KDE Dolphin (KIO)** (`davs://<quark>/dav/files/`) | **Yes** — appears automatically under **Other Locations / Network** while Network drive is on | Prompts once on first connect to accept certificate | Uses `davs://` scheme when pasting manually (Settings shows `https://` and notes `davs://` for Linux). `TXT path=/dav/files/` opens the internal drive root directly. |
| **Linux — `davfs2`** (`mount -t davfs https://<quark>/dav/files/ /mnt/quark`) | No (CLI / `/etc/fstab` mount) | Place Quark's PEM certificate in `/etc/davfs2/certs/` and reference via `trust_server_cert` | Supports POSIX tools (`cp`, `vim`, `rsync --inplace`) over Class 2 locks and atomic `PUT`. |
| **Android — Material Files, DAVx5 (WebDAV Mounts), Solid Explorer, MiXplorer** | No (paste `https://` URL from Settings) | Prompts once on first connect (`cert4android` / app pin) and pins certificate | Stock Android Files lacks built-in WebDAV; DAVx5 exposes the mount to every Android app through Storage Access Framework (SAF). |
| **Windows File Explorer (`WebClient`)** | No (Map network drive with `https://` URL) | **Rejects untrusted self-signed certs with no prompt** — requires certificate / per-Quark root CA imported into Windows **Trusted Root Certification Authorities** | Requires HTTPS (Quark never recommends weakening `BasicAuthLevel`). `WebClient` caps downloads to 50 MB by default (`HKLM\SYSTEM\CurrentControlSet\Services\WebClient\Parameters\FileSizeLimitInBytes`); use the Quark app for multi-GiB transfers. |

## Compliance verification runbook (`litmus` & client smoke checks)

Run RFC 4918 compliance verification with [`litmus`](http://www.webdav.org/neon/litmus/) against a local Quark
instance before shipping changes to `internal/webdav/`:

1. **Start local PostgreSQL and the HTTPS backend** (or plain HTTP on `127.0.0.1:8080`, since `/dav/` permits loopback
   for local testing; HTTPS with `-k` exercises the full TLS path):
   ```bash
   make serve/postgres
   make watch/backend/secure
   ```
2. **Enable Network drive and mint a dedicated test account + `dav:read-write` device password:**
   - Sign in as admin, turn **Settings → Network drive** on (`PUT /api/v1/settings/network-drive` with
     `{"enabled": true}`), create or use a test account (for example `litmus`) granted the **Files** app, and create a
     `dav:read-write` device password in **Settings → Network drive**.
   - Create an empty scratch directory under the test account's home folder so `litmus` owns its target collection:
     `https://127.0.0.1/dav/files/users/litmus/litmus-run/` (or `http://127.0.0.1:8080/dav/files/users/litmus/litmus-run/`
     against `make watch/backend`).
3. **Run the `litmus` test suites:**
   ```bash
   TESTS="basic copymove props locks http" \
     litmus -k https://127.0.0.1/dav/files/users/litmus/litmus-run/ litmus "<device-password>"
   ```
4. **Expected results and intentional security deviations:**
   - **`basic`**, **`copymove`**, **`locks`**, and **`http`**: pass (covering `OPTIONS`, `PUT`, `GET`, byte ranges,
     conditional `If-Match` / `If-None-Match`, `MKCOL` `405`/`409`/`415`, `DELETE`, `MOVE`/`COPY` overwrite and depth
     semantics, exclusive `LOCK`/`UNLOCK`, lock refresh, `If:` tagged/untagged token evaluation, and lock-null files).
   - **`props` intentional deviations (by design, never weaken):**
     - `PROPFIND` with `Depth: infinity` returns `403 Forbidden` with `<D:propfind-finite-depth/>` (RFC 4918 §9.1
       compliant refusal to prevent unbounded full-drive traversal).
     - Arbitrary dead-property `PROPPATCH` writes return `403 Forbidden` inside `207 Multi-Status`:
       Quark deliberately persists no arbitrary XML dead-property store on disk or in PostgreSQL, accepting only
       validated `urn:schemas-microsoft-com:` Win32 timestamp/attribute properties (`Win32LastModifiedTime` updates
       mtime via `files.SetModifiedTime`) and protecting RFC 4331 quota properties with
       `<D:cannot-modify-protected-property/>`.
5. **Clean up:** Revoke the temporary `litmus` device password and delete `users/litmus/litmus-run/` (which lands in
   Quark's Trash and can be emptied from the app).

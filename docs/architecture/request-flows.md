# Request flows

The paths below cover most of what the backend does at runtime. Each diagram names the package that owns each
step, so it doubles as a map for where to start reading.

## Sign-in and an authenticated request

```mermaid
sequenceDiagram
    autonumber
    actor U as User
    participant App as Flutter app<br/>AuthService
    participant MW as middleware
    participant H as api/v0/auth
    participant A as authutil
    participant DB as quark.db

    U->>App: username + password
    App->>MW: POST /api/v1/auth/login
    MW->>MW: auth rate limiter (per client IP)
    MW->>H: exempt path, no session needed
    H->>A: Login(params)
    A->>DB: users, verify password hash
    A->>DB: insert sessions row
    A-->>H: token
    H-->>App: 200 + token (+ session cookie)
    App->>App: store token in AppSettings

    App->>MW: GET /api/v1/files?path=… (Authorization: Bearer)
    MW->>DB: session lookup, account enabled?
    MW->>H: handler with deps in context
    Note over H: accessutil.Load(principal) once,<br/>then check every path in memory
```

## Streaming upload (resumable, chunked)

Large files use an upload session, so a dropped connection resumes instead of restarting and no chunk is ever
held whole in memory.

```mermaid
sequenceDiagram
    autonumber
    participant App as UploadManager<br/>ResumableUploadService
    participant H as api/v0/files
    participant U as uploadutil.SessionStore
    participant V as vfs (StorageServiceVFS)
    participant Bus as eventbus
    participant Idx as content indexer

    App->>H: POST /files/upload-session (path, size)
    H->>U: create session, staging file on the target device
    H-->>App: session id
    loop each chunk
        App->>H: PUT /files/upload-session/{id} (offset)
        H->>U: io.Copy request body → staging file
        H-->>App: bytes received
    end
    H->>V: MoveFileIn(staging → final path)
    Note over V: rename, not copy: a 4 GiB file is never written twice
    H->>Bus: publish upload
    Bus-->>Idx: index text content (FTS5)
    Bus-->>App: event over WebSocket
```

Small files take `POST /files/upload`, which streams the multipart body straight into `vfs.Write`. With
`baseSha256` it replaces a file only while it still holds that content, and answers `412` otherwise (see
[A save from a known copy](versions.md#a-save-from-a-known-copy)). An abandoned
session is swept by the upload-session sweeper.

A session may be opened with the file's `sha256`. The last chunk then streams the staging file through SHA-256
before the move: a match completes and returns the hash, and a mismatch is a `422` that ends the session, so a
file that fails the check never lands and no event is published for it.

Phone backup is the client that sends one. On iOS and Android, `PhoneBackupController` runs while the app is
open: it lists the phone's photo library, skips what its on-phone ledger says the Quark holds, hashes the rest,
asks `POST /photos/known-hashes` about up to 1000 hashes at a time, and uploads only the unknown ones through a
session carrying the hash, two at a time. A file enters the ledger once the Quark has verified it, and a session
cut off mid-file is resumed by the next run from the offset `GET /files/upload-session/{id}` reports. A run first
waits for `ConnectionController.whenSettled`, and one that ended out of reach or waiting for Wi-Fi starts again when
the connection turns to home or remote, or Wi-Fi returns, while the app is on screen (#5564).

The Linux and macOS apps send the folders a person chooses the same way (#5574). `ComputerBackupController` runs when
**Back up now** is pressed, and when `ComputerBackupScheduler` says so (#5575): at start, after waking, every 6 hours,
and for the paths `ComputerFolderWatcher` reports, once they have been left alone. A run lists the folders or just those
paths, skips what its ledger on the computer holds with the same size and time, and hashes the rest. It asks
`POST /files/known-hashes` about new files, and sends what the Quark lacks through `VerifiedUploader` with `keepBoth`. A
changed file is sent with `overwrite` and the hash of the copy sent before, so the old one becomes a version (#5576),
and with `keepBoth` after a 412. A file renamed on the computer is moved
on the Quark with `PUT /files`, after a session opened with its hash answers that the Quark's copy is unchanged.

On iOS the same run also starts while the app is closed (#4164). `PhoneBackupBackground.swift` registers a
`BGProcessingTask` and a `BGAppRefreshTask` and hands each wake over the `org.autobutler.quark/phone_backup` channel
to the app's own engine, or to an engine with no view running `phoneBackupBackgroundMain` when the app is not
running. A refresh backs up the newest few files. A file of 32 MiB or more, outside a Live Photo, goes to a
background `URLSession` as one `PUT` of every byte the Quark lacks, so it keeps uploading after iOS suspends the
app. The session accepts a self-signed certificate only when it matches the Quark's pin. Its answer waits on disk,
and the next run writes the file to the ledger only when that answer carries the hash the phone read.

While Quark is open, ordinary photos of 512 KiB or more go to that `URLSession` too (#5568), so they finish after the
person leaves the app. It holds at most 12 files, four of them 32 MiB or more, counted across runs: each is an open
session on the Quark and a copy on the phone. The run sends the rest itself, and at the end waits while its photos
keep landing. A photo whose bytes are already on their way is never sent a second time. Live Photos, background wakes
and remote access keep sending ordinary photos through the app.

A long background run, Android's or an iPhone's `BGProcessingTask` but not its short refresh, first calls
`ConnectionController.connectForRun` (#5566, #5567): the home address, then remote access over a tailnet node of its
own, unless remote access is paused on the phone. `endRun` stops that node on every way out, including the phone
taking the time back while it still connects. There is one node per process: `tsnetbridge` marks a run's node as a
background one, so the app's own start closes it first and waits until it is gone, and ending the run never touches
the app's node.

An original that is only in iCloud is left until everything on the phone is sent (#5570). Then, except in a refresh
wake, the run has `PhoneICloudDownloads.swift` stream two at a time into temporary files over the
`org.autobutler.quark/phone_icloud` channel, sends each the same way, and deletes it. The channel can cancel a
download, which leaving Wi-Fi with Wi-Fi only on does, and it refuses one that would leave less than 512 MiB free.

`PhoneFreeUpController` is the only code that deletes from the phone, and only on request. It offers what the
ledger holds unchanged, asks `POST /photos/known-hashes` again with every file's ledger hash just before
deleting, and hands the phone only the assets whose every file the Quark confirmed. The phone's own prompt does
the deletion, into its recently deleted items.

On Android the same run starts while the app is closed too (#4165), over the same channel. `PhoneBackupScheduler.kt`
asks WorkManager for a periodic wake about every hour and a MediaStore content-URI wake soon after a new photo or
video, both under the Wi-Fi only (unmetered network) and Only while charging constraints. Each wake is a
`PhoneBackupWorker`, and `PhoneBackupBackground.kt` hands it to the app's own engine or to an engine with no view,
as iOS does. Android has no background uploader to hand a file to; instead a wake with more than ten files to send
reports its progress and the worker becomes a `dataSync` foreground service with a notification.

## Live events

```mermaid
sequenceDiagram
    autonumber
    participant App as EventsService
    participant H as api/v0/events
    participant Bus as eventbus
    participant Acc as accessutil
    participant P as any mutating handler

    App->>H: GET /api/v1/events (WebSocket upgrade, ?token=)
    H->>Bus: subscribe
    P->>Bus: Publish(move, path, newPath)
    Bus->>H: event
    H->>Acc: may this user read path?
    alt readable (or admin)
        H-->>App: JSON FileEvent
        App->>App: controllers refresh the affected view
    else not readable
        H->>H: drop
    end
    Note over H: account_changed for a disabled user closes the socket
```

## Background job (video transcode)

```mermaid
stateDiagram-v2
    [*] --> pending: POST /videos/transcode
    pending --> running: lane has capacity
    running --> completed: remux finished, output written
    running --> failed: error
    running --> pending: server shutdown, or its instance died
    pending --> canceled: DELETE /jobs/:id
    running --> canceled: DELETE /jobs/:id
    failed --> pending: POST /jobs/:id/retry
    completed --> [*]
    canceled --> [*]
```

A job is a row in the `jobs` table, so history survives a restart. A running row names the instance that owns
it, which keeps it with a heartbeat, so several instances can share the queue. Every transition publishes a `job_*` event;
`GET /api/v1/jobs` remains the source of truth for the Jobs page.

## Vault unlock

Each account's vault is end-to-end encrypted (#3456). The Quark stores the account's vault key only wrapped and
every item only as ciphertext, so unlocking is work the app does; the Quark serves bytes it cannot open.

```mermaid
sequenceDiagram
    autonumber
    actor U as User
    participant App as VaultController<br/>AccountCrypto
    participant H as api/v0/vault<br/>(signed-in, not admin)
    participant V as vaultutil
    participant DB as vault_keys · vault_items

    App->>H: GET /vault/key
    H->>V: GetKey(caller's user id)
    V->>DB: the caller's row only
    H-->>App: wrapped key + kdfParams, or 404 (no vault yet: offer setup)
    U->>App: login password
    App->>App: Argon2id over the auth salt, HKDF "vault-wrap",<br/>open the wrapped key (a wrong password sends nothing)
    App->>H: GET /vault/items
    H-->>App: the caller's items: ciphertext, nonce, formatVersion
    App->>App: XChaCha20-Poly1305 open each item in memory
    Note over App: search, folders, import and export run on the decrypted items.<br/>Lock, 15 min idle or sign-out forgets the key
```

Setup is the same in reverse: the app makes a random 32-byte key, wraps it under the password's `vault-wrap` key,
and under the recovery phrase's `recovery-vault-wrap` key when the user typed the phrase at setup, and stores it
with `PUT /vault/key`. That request carries the password's auth key as `password`, which the Quark re-confirms
first (403 for any other password, under the sign-in rate limit), so the key is only ever wrapped under the login
password. It refuses a second key with 409, so a vault's key is never replaced, only re-wrapped. A password change, a recovery and a new recovery phrase send the key re-wrapped as `vaultKey` in
`PUT /auth/password`, `POST /auth/recover` and `PUT /auth/recovery-key`, in the same transaction as the credential
(`POST /auth/recover/vault-key` hands a recovery the wrapped key first). Every write publishes `vault_changed`,
which `accessutil.FilterEvent` delivers only to the account whose vault it is, so its other sessions read the
vault again. `DELETE /vault` removes the key and every item, the way out for a vault nothing opens any more. It
re-confirms the login password's auth key the same way, under the same rate limit, so a session alone cannot wipe
a vault (#3615).

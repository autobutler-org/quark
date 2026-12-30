# Backend

The backend is one Go module (`github.com/autobutler-org/quark`) built on gin. Its layering is strict: a
handler never touches SQL or the filesystem directly, and business logic never sees a `*gin.Context`.

## Layers

```mermaid
flowchart TB
    subgraph http["HTTP layer — internal/server"]
        mw["middleware/<br/>rate limit · inject deps · auth · device tracking"]
        routes["routes.go<br/>mounts every router under /api/v1"]
        handlers["api/v0/&lt;segment&gt;/<br/>one handler per file"]
        admin["RequireAdmin group<br/>admin · settings · storage · version · devices"]
    end

    subgraph logic["Business logic — pkg/util/*util"]
        files["fileutil · uploadutil · searchutil"]
        media["photoutil · albumutil · videoutil<br/>thumbnailutil · transcodeutil"]
        auth["authutil · accessutil"]
        ops["storageutil · jobutil · workerutil<br/>settingsutil · updateutil"]
        vault["vaultutil"]
        bus["eventbus"]
    end

    subgraph infra["Infrastructure"]
        vfs["pkg/vfs<br/>VFS registry + metadata"]
        db["internal/db<br/>sqlc queries + migrations"]
        backup["pkg/backup"]
    end

    disk[("Disk / USB drives")]
    postgres[("PostgreSQL")]

    mw --> routes --> handlers
    routes --> admin --> handlers
    handlers --> files & media & auth & ops & vault
    files & media --> vfs
    files & media & auth & ops & vault --> db
    ops --> backup
    files & media & ops --> bus
    vfs --> disk
    vfs --> postgres
    db --> postgres
    backup --> disk
```

The handler contract, from `AGENTS.md`:

1. Pull `deps` out of the request context: `ctxutil.Get[deputil.Dependencies](c, "deps")`.
2. Parse the request into a `pkg/util` `…Params` struct and call the service.
3. Return a `*serverutil.Response` (`Ok().WithData(…)`, `InternalServerError(err)`, …); return `nil` only when the
   handler streamed the response itself.

Directory names match URL segments (`/api/v1/albums/*` → `api/v0/albums/`), packages are named `v0_<segment>`,
and `scripts/check-go-structure.bash` enforces the file layout and keeps handlers off `os`: file access goes
through `pkg/vfs` (see [Data](data.md#virtual-filesystem)).

## Dependency graph

`deputil.Dependencies` is the single object every layer receives. `NewDependencies()` builds an empty graph with
the always-present pieces (rate limiters, upload session store); `DefaultDependencies()`
connects the real ones. Tests start from the empty graph and chain `With…` builders to inject fakes.

```mermaid
classDiagram
    class Dependencies {
        <<interface>>
        Database() DatabaseSqlc
        StorageService() StorageService
        VFSRegistry() vfs.Registry
        MetadataStore() vfs.MetadataStore
        EventBus() eventbus.Bus
        JobQueue() jobutil.Queue
        FileIndex() indexutil.FileIndex
        UploadSessions() uploadutil.SessionStore
        AuthRateLimiter() Limiter
        ChatRateLimiter() Limiter
        IOSemaphore() Semaphore
    }
    Dependencies --> DatabaseSqlc : quark.db
    Dependencies --> StorageService : managed devices
    Dependencies --> Registry : a files namespace per device
    Registry --> StorageServiceVFS
    StorageServiceVFS --> StorageService : finds its device
    Dependencies --> Bus
    Dependencies --> Queue
    Queue --> DatabaseSqlc : jobs table
    Queue --> Bus : job_* events
```

## Middleware chain

`middleware.Use` runs before any route is registered, so every request passes through the same chain.

```mermaid
flowchart LR
    req([request]) --> rl{"rate limit<br/>auth paths 5 r/s"}
    rl -- over --> r429([429])
    rl --> inject["inject deps<br/>into context"]
    inject --> authz{"requireAuth<br/>/api/* only"}
    authz -- "exempt path<br/>(setup, login, recover, status)" --> next
    authz -- "Bearer · cookie · Basic<br/>?token= on media paths" --> valid{"session valid<br/>& account enabled?"}
    valid -- no --> r401([401])
    valid -- yes --> next["track device"]
    next --> admin{"admin route?"}
    admin -- "yes, not admin" --> r403([403])
    admin -- ok --> handler[[handler]]
```

`?token=` is accepted only on paths where a header cannot be set (media streaming, downloads, the WebSocket).

## Startup

`server.StartServer` wires the background services before it opens the listener.

```mermaid
sequenceDiagram
    autonumber
    participant main as quark serve
    participant deps as DefaultDependencies
    participant s as StartServer
    participant bg as background workers
    participant gin as gin engine

    main->>deps: connect quark.db, run migrations
    deps-->>main: storage service, VFS registry, event bus, job queue
    main->>s: StartServer(deps, opts)
    s->>s: remove stale update backups, register health collector
    s->>s: SetupFilesDir, repairHomes (every account gets a home + grant)
    s->>bg: job queue (transcode handler), sync worker
    s->>bg: FileIndex.BuildAndWatch, content indexer + backfill
    s->>bg: USB monitor (5 s)
    s->>bg: session purge (24 h), trash purge (1 h), upload-session sweeper
    s-->>bg: remote access through the host's tailscaled, if enabled
    s->>gin: middleware.Use, setupRoutes, Swagger, SPA fallback
    s->>gin: listen on :443 (TLS 1.3) or :8080
```

## Background work

| Worker                 | Package                         | Trigger              | Effect                                                    |
| ---------------------- | ------------------------------- | -------------------- | --------------------------------------------------------- |
| Job queue              | `jobutil` + `transcodeutil`     | enqueued job rows    | runs video transcodes per lane, publishes `job_*` events  |
| Sync worker            | `pkg/backup`                    | file events          | keeps snapshots on a backup device in sync                |
| File index             | `indexutil.FileIndex`           | VFS walk + events    | `file_index` table of files across managed devices       |
| File hashes            | `files.HashFiles`               | startup + 1 min after a change | `file_hashes` rows for files no upload hashed (#5577) |
| Content indexer        | `internal/server/content_indexer.go` | upload / move / delete | FTS5 rows for text documents; backfill at startup  |
| USB monitor            | `server.usbDeviceMonitor`       | every 5 s            | auto-mounts new drives                                    |
| Session purge          | `authutil`                      | startup + 24 h       | deletes expired sessions                                  |
| Trash purge            | `trashutil` + `accessutil`      | startup + 1 h        | deletes expired trash on every device namespace, and its access rows |
| Upload sweeper         | `uploadutil.SessionStore`       | interval             | removes abandoned chunked uploads                         |

## Event bus

`pkg/util/eventbus` is an in-process pub/sub. Publishers never block: a subscriber that falls behind drops
events, so clients treat events as a hint to refresh and the REST endpoints as the source of truth.

| Kind group | Kinds                                                                                     |
| ---------- | ----------------------------------------------------------------------------------------- |
| Files      | `upload`, `delete`, `move`, `new_folder`, `trash_changed`                                   |
| Jobs       | `job_queued`, `job_started`, `job_progress`, `job_completed`, `job_failed`, `job_canceled` |
| Backup     | `backup_started`, `backup_progress`, `backup_completed`, `backup_failed`                   |
| Chat emoji | `chat_emoji_changed`, naming no emoji, delivered to everyone                              |
| Chat rooms | `chat_room_changed`, with the channel and the accounts in its voice room, delivered to the channel's readers |
| Chat names | `chat_nicknames_changed`, naming no account, delivered to everyone                        |
| Vault      | `vault_changed`, delivered only to the account whose vault it is                          |
| Feeds      | `feed_changed`, delivered only to the account whose subscription changed                  |
| Photo tags | `photo_tags_changed`, delivered only to the account whose tags changed                    |
| Photo edits | `photos_changed`, naming only the photos the account can read                   |
| Accounts   | `account_changed`, `access_changed`                                                       |
| Settings   | `feature_flag_changed`, `public_settings_changed`                                         |
| Device     | `hostname_changed`                                                                        |

## Voice rooms

`internal/voice` passes the sound of chat's voice rooms along with
[LiveKit](https://github.com/livekit/livekit), which Quark runs as a child process (#5935). It needs
`livekit-server` 1.14.1 or later in 1.x on `PATH`; without it, joining a room answers 409 with the reason
`voice_unavailable`, and `quark doctor` says what to install.

- **Life of the process.** The first join of any room starts it, and it runs until Quark stops. If it dies, every
  room is emptied and the next join starts it again. It also restarts when `QUARK_VOICE_ADDRESS` leads to a new address
  and somebody joins while nobody else is in a room. Its API secret is random at each start.
- **Ports.** LiveKit's API and signaling are on loopback. An app reaches the signaling at
  `/api/v1/chat/rooms/signal/`, which checks the sign-in and the room token and passes neither the session nor the
  caller's address on. The sound uses UDP 41911, or the port in `QUARK_VOICE_PORT`.
  LiveKit offers this machine's addresses, and the one in `QUARK_VOICE_ADDRESS` for callers outside a router or NAT.
- **Who may do what.** `chat.RoomTracker` decides, and `voice.Server` applies it: a token opens one room for one
  minute, and losing the right to talk or read takes effect on the open connection.
- **No outside servers.** The STUN server LiveKit names to its clients is the Quark itself.

# Architecture

Quark is a self-hosted personal cloud. One Go binary runs on a device in the user's home, serves a REST and
WebSocket API, and embeds the Flutter web build; the same Flutter app also ships to iOS and Android. User files
live on disk — the internal data directory plus any USB drives Quark manages — and PostgreSQL holds only what cannot
live on disk: accounts, sessions, albums, access grants, jobs, the search index, and each account's vault as ciphertext.

This page is the one-screen summary. The detail, with diagrams, lives in [`docs/architecture/`](docs/architecture/README.md).

```mermaid
flowchart LR
    subgraph Clients
        web[Flutter web<br/>served by Quark]
        mobile[Flutter iOS / Android]
    end

    subgraph Device["Quark device (Linux or macOS)"]
        bin["quark serve<br/>Go + gin"]
        postgres[("PostgreSQL")]
        disk[("Data dir +<br/>managed USB drives")]
    end

    tailnet(["Tailscale tailnet<br/>(optional remote access)"])

    web -- "HTTPS / WSS :443" --> bin
    mobile -- "HTTPS / WSS" --> bin
    mobile -. remote .-> tailnet -. host tailscaled .-> bin
    bin --> postgres
    bin --> disk
```

## The two halves

| Half     | Where                                          | Shape                                                                                  |
| -------- | ---------------------------------------------- | -------------------------------------------------------------------------------------- |
| Backend  | `cmd/`, `internal/`, `pkg/`, `sql/`            | vertical `internal/<domain>` packages (HTTP handlers + domain logic) → shared `pkg/util` primitives, `pkg/vfs`, `internal/db` (sqlc) → disk + PostgreSQL |
| Frontend | `lib/`, `packages/`                            | pages → controllers → services (HTTP / WebSocket); visuals from `quark_widgets`        |

## Load-bearing ideas

- **Vertical domain packages.** Each backend feature domain lives in `internal/<domain>` (for example `internal/files`, `internal/photos`, `internal/chat`, `internal/calendar`, `internal/system`) with its HTTP handlers, Huma OpenAPI specs, and domain service logic grouped by topic rather than split into one file per route.
- **Explicit dependencies.** Each router takes a narrow `Deps` struct constructed in `internal/server/routes.go` from `server.Deps` (database, storage service, VFS registry, event bus, job queue, rate limiters). No package-level mutable state.
- **Files stream, never buffer.** File content moves as `io.Reader` / `io.Writer`; a 4 GiB upload costs
  megabytes of heap.
- **Every mutation publishes an event.** The event bus fans out to `/api/v1/events` over WebSocket, filtered by
  what each user can read, so every open client refreshes.
- **Access is path-based.** `path_access` grants are additive down the tree; admins bypass them.
- **SQL goes through sqlc**; migrations are numbered and forward-only.
- **Reusable UI lives in `packages/quark_widgets`**: data in, callbacks out, no services, no routing.

## Read next

| Doc                                                              | Covers                                                      |
| ---------------------------------------------------------------- | ----------------------------------------------------------- |
| [System context](docs/architecture/system-context.md)            | deployment, clients, storage devices, remote access         |
| [Backend](docs/architecture/backend.md)                          | layers, startup, dependency graph, middleware, background work |
| [Request flows](docs/architecture/request-flows.md)              | auth, streaming upload, live events, background jobs        |
| [Data](docs/architecture/data.md)                                | the PostgreSQL database, schema, VFS, the vault              |
| [Frontend](docs/architecture/frontend.md)                        | Flutter app layers, routing, the widget package             |
| [Styling](docs/architecture/styling.md)                          | design tokens, the theme, and what keeps pages visually consistent |
| [Build and tooling](docs/architecture/tooling.md)                | code generation, checks, how the knowledge base stays true  |

Contributor rules — where a file goes, what a check enforces — are in [`AGENTS.md`](AGENTS.md).

# An instance id, and a data root split into shared and instance-local

**Status: slices 1, 2, 3 and 6 built, 4 decided and ticketed, 5 dropped** (#3088, parent #2964). The pull request that adds this document also
builds the first slice, [one instance id](#slice-1-one-instance-id-built). The root split is not built: it needs
answers to the [open questions](#open-questions) first.

## Where #3088 stands

#3088 was written from the multi-instance audit
([`docs/architecture/multi-instance-audit.md`](../architecture/multi-instance-audit.md), row D10) before any of its
dependents were built. Those have since merged without it, each solving its own part:

| #3088 named it a prerequisite for | What merged instead |
| --- | --- |
| The tmp wipe (F1) and transcode staging (F2) | #2968 added `storageutil.InstanceID()` and scoped scratch to `<data dir>/tmp/<instance id>/` |
| Job leases (J1) | #2966 gave the job queue a random name of its own for the `jobs.owner` column |
| The tailnet state dir (M2) | #2969 turns remote access off in multi-instance mode |
| The database DSN | PostgreSQL is the only database, configured by `QUARK_DATABASE_URL` |

So a running process had four unrelated random names: the tmp directory's instance id, the job queue's owner, the
event relay's origin id, and one more per maintenance loop. Only the first could be set by an operator, and none
appeared in the log, so a `jobs.owner` value could not be traced to the process that wrote it.

What is still open against the acceptance criteria:

| Acceptance | State |
| --- | --- |
| Every instance has a stable id, visible in logs and in a lease/owner column | Slice 1, below. "Stable across restarts" only when `QUARK_INSTANCE_ID` is set |
| Shared files root, database DSN and instance-local state dir are configured separately | DSN done. The data dir still has no override, and there is no instance-local state dir |
| Single-instance installs keep working with no configuration | Holds today, and every slice below keeps it |
| Every path under the old data dir is classified in the audit doc | Done with this pull request: the audit's path disposition table now covers every path the server still writes under the data dir |

## Slice 1: one instance id (built)

`pkg/util/storageutil/instance.go` is now the one source of a process's identity, in two forms.

- **`InstanceID()`** names the instance. It is `QUARK_INSTANCE_ID` when that is set to a safe single path component
  (letters, digits, `-`, `_`, `.`, at most 128 characters), and otherwise `inst-<random>`, made once per process.
  It names the scratch directory `<data dir>/tmp/<instance id>/`, as before.
- **`InstanceOwner()`** names this start of the instance. It is what goes in a lease or owner column and on
  anything sent to peers: `jobs.owner`, `maintenance_runs.owner`, and the event relay's origin id. With a
  configured id it is `<instance id>:<random>`; with a generated id it is the id itself, which is already new on
  every start.

The server logs both at startup: `[server] instance id pod-a (owner pod-a:k3j…)`.

### Why the owner is not just the id

A lease owner has to change on every start, and an operator-set id does not.

- The job queue's heartbeat (`HeartbeatJobs`) renews every running row with its owner's name. If a restarted process
  kept the name, its heartbeat would keep alive the rows its predecessor left `running`, which nothing is running
  any more. They would never be taken back.
- The event relay drops notifications carrying its own origin id. Two processes sharing one, during a rolling
  restart or through a copied configuration, would silently drop each other's events.

Keeping the id as the owner's prefix still satisfies "visible in a lease/owner column": a row names the instance
that holds it, and the suffix says which start.

### What slice 1 does not do

- **It persists nothing.** With no `QUARK_INSTANCE_ID` the id is new on every start. A persisted id needs somewhere
  instance-local to live, which is the root split below. Writing it into today's data dir would hand every
  instance on a shared mount the same id.
- **It does not catch two processes given the same `QUARK_INSTANCE_ID`.** That is already unsafe today:
  `ClearTmpDir` removes `tmp/<own id>/` at startup, so the second process would delete the first one's live upload
  staging. Slice 2 closes this.
- **It does not label `/health`** (audit row S15, slice 6) or prefix every log line. The startup line is enough to map a log
  stream to an owner value.

## The root split (proposed)

Everything on disk hangs off `storageutil.GetDataDir()`, which is derived from the operating system user
(`/var/lib/quark/data` for the `quark` user, `~/quark/data` otherwise) and cannot be overridden. About seventy
call sites read it directly.

The audit's path disposition table shows the split is not "files versus everything else". Several things outside
`<files dir>` have to be the same on every instance:

| Under the data dir | Why it is shared |
| --- | --- |
| `files/`, `trash/` | The user's content |
| `chat-attachments/` | Chat file ciphertext, referenced by database rows |
| `tmp/<instance id>/` | Upload staging moves into `files/` by rename, so it has to be on the same filesystem |
| `server-identity.pem` (the server identity, #3217) | Clients pin its public key. Two instances with different keys look like an impostor |
| `restic.key`, `secrets/offsite-creds.key` | Whichever instance claims a backup job has to open the repository and the sealed bucket keys |
| `gdrive-tokens/` | Whichever instance claims a Google Drive import needs the refresh token |

And some are per-host by nature: `certs/`, `mounts/`, and the derived caches (`cache/thumbnails/`, `cache/comics/`,
`cache/lyrics-lookup/`).

So the proposal is three settings, of which one exists:

| Setting | Holds | Default |
| --- | --- | --- |
| `QUARK_DATA_DIR` / `--data-dir` | The shared root: everything in the first table | Today's derived data dir |
| `QUARK_DATABASE_URL` | The database (exists) | The local PostgreSQL |
| `QUARK_STATE_DIR` / `--state-dir` | The instance-local state dir: certs, mounts, caches, and a persisted instance id | The data dir, so a single-instance install sees no change and nothing moves on upgrade |

One shared root rather than a "files root" setting: `files/`, `trash/` and `tmp/` are already siblings because
they have to share a filesystem, and the keys and attachments beside them need the same mount. A separate files
setting would let an operator split what must stay together.

### Slices

Each is one reviewable pull request, in this order.

1. **One instance id.** Built.
2. **Refuse a duplicate instance id.** Built in #5625 (`internal/db/instance_lock.go`). At startup, before it clears
   its tmp directory, a server with a configured id takes a PostgreSQL session advisory lock keyed on the schema and
   the id, and holds it for the life of the process. A taken id is retried for 45 s, which covers a restart and a
   host that vanished, and then the server refuses to start. No table and no migration.
3. **`QUARK_DATA_DIR`.** Built in #5626 (`pkg/util/storageutil/data_dir.go`). `GetDataDir()` honors the override, `quark serve` takes `--data-dir`, and
   both NixOS modules have a `dataDir` option. This is small in code and wide in effect: every one of the
   seventy call sites follows it, `GetDataDirForDevice("/")` has to agree with it, and `quark bundle` and
   `quark movetopostgres` already default a flag from it. The test harnesses isolate the data dir through `HOME`
   and have to keep working with the variable unset.
4. **`QUARK_STATE_DIR`, and move the per-host paths to it.** Add `storageutil.GetStateDir()`, defaulting to the
   data dir. Point `certs/`, `mounts/` and the three caches at it. With the default nothing moves; with it set, the
   caches rebuild on demand, which is what the audit says they may do.
5. **Persist the id in the state dir** when `QUARK_INSTANCE_ID` is unset and the state dir is not the data dir.
   Only then is the id stable with no configuration.
6. **Label `/health` with the instance id** (S15). Built in #5628, as `instanceId`.

Slices 3 and 4 touch every domain that stores something, so they get the multi-instance harness
(`make test/multiinstance`) extended to run two instances with separate state dirs over one data dir.

## Open questions

1. **Are the downloaded packs shared or instance-local?** `maps/tiles/`, `lensfun/` and `dictionaries/` are
   fetched when someone asks for them. The audit calls them instance-local because they can be downloaded again,
   but a pack an admin installed through instance A is then missing on instance B, which looks like a bug.
   Recommendation: shared, under `QUARK_DATA_DIR`.
2. **Should the secrets stay files?** `server-identity.pem`, `restic.key`, `secrets/offsite-creds.key` and
   `gdrive-tokens/` work as files on the shared root. `offsite-creds.key` is deliberately kept out of the database
   so a database dump never carries working bucket credentials (#4448), so moving the others into rows would
   leave two patterns. Recommendation: keep them files on the shared root.
3. **Is a persisted id wanted at all?** In a container the natural id is the pod name, passed as
   `QUARK_INSTANCE_ID` through the downward API, and the appliance runs one instance. Slice 5 may be unnecessary;
   it is listed because the issue asks for a stable id.
4. **Does the appliance need `QUARK_DATA_DIR`?** It lets the NixOS module put the data on a second disk without a
   bind mount. If nobody needs that, slice 3 is only for containers and can default from the image.

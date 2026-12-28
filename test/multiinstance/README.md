# Multi-instance harness

Several Quark instances on one PostgreSQL and one shared files directory, behind a load balancer with no
affinity (#2971). It is where each sub-issue of epic #2964 proves its "done when", and CI runs it on every
backend change, so a change that brings back per-process state breaking a case fails.

## How it runs

Each test starts its own cluster: a migrated PostgreSQL database (`dbtest.MigratedURL`), a shared files directory,
and instances of `QUARK_BINARY` started one after another. Every instance has a `HOME` of its own, so its data
directory, `tmp`, certificates and logs are its own, and its files directory is a symlink to the shared one.
The access checks resolve the files root through its symlinks, so the link stands in for a network mount.

Two tests run at a time (`-parallel 2` in the Makefile), because they mostly wait. Each cluster needs a database to
itself: PostgreSQL passes the events of `quark_events` to every connection of a database. Three clusters at once go
past the 100 connections PostgreSQL allows by default. `TestRollingUpgrade` runs alone and starts on an empty schema
(`dbtest.PostgresURL`), because the previous release runs its own migrations.

The balancer is an `httputil.ReverseProxy` in the test, round-robin over the instances that answered their
last health check (`/api/v0/health/ready`, falling back to `/api/v0/auth/status` for older releases, four
times a second), the way a cloud load balancer behaves.
Websockets pass through it. Most cases address the instances directly instead, so "made on one, used on the
other" never depends on where the balancer happened to send a request.

These are host processes, not containers: the release image downloads a published release and cannot run the
build under test, and processes need no Docker.

## Cases

| Test | Done when of | State |
| --- | --- | --- |
| `TestSessionsAreShared` | sessions (audit, "Confirmed safe") | passes |
| `TestSharedFileWrites` | #2968: no lost writes, partial reads or staging files left | passes |
| `TestStateDirsOverOneDataDir` | #5627: two instances on one data directory keep their caches in their own state directories | passes |
| `TestDuplicateInstanceIDIsRefused` | #5625: a second process with a running instance's id refuses to start | passes |
| `TestJobOwnership` | #2966: a late instance leaves a running job alone; a killed owner's running job is finished by another | passes |
| `TestEventsCrossInstances` | #2965: an upload is live on the other instance's socket; a share works on both | passes |
| `TestChunkedUploadSplitAcrossInstances` | #2967: a chunked upload spread over both | passes |
| `TestDownloadTokenAcrossInstances` | #2967: a download token issued by one, used on the other | passes |
| `TestLoginLockoutAcrossInstances` | #2967: lockout after as many failures as on one instance | passes |
| `TestRollingUpgrade` | #2970: previous release to this build, one instance at a time, under load | passes |
| `TestRollingRestart` | #2970: rolling SIGTERM restart of two instances of this build under load | passes |
| `TestBalancerSpreadsRequests` | the harness: the balancer reaches every instance | passes |

`TestJobOwnership` holds a music rescan running with a named pipe in the library: the scan's open of it blocks
until a writer opens it too. With one instance running the job, it starts a second and requires the job to stay
running on its first attempt for 15 s, through the newcomer's first heartbeats. It then kills the owner, lets the
pipe go, and requires the second instance to finish the job on a later attempt once the 60 s lease runs out. A job
that finishes any other way before either check fails the test.

## Run

```bash
make serve/postgres
make test/multiinstance
```

| Variable | Purpose |
| --- | --- |
| `QUARK_BINARY` | The build under test (the Makefile passes `build/quark`) |
| `QUARK_PREVIOUS_BINARY` | The release the rolling upgrade starts from. Unset, that case skips; CI downloads the newest release that has its files |
| `QUARK_DATABASE_URL` | The PostgreSQL every instance shares; the Makefile sets it |

A failing test prints the last 40 lines of every instance's log.

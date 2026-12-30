# CI images

Three Ubuntu 22.04 images, the release the AppImage bundles from, each with the
Actions runner. Each one is the runner pod for its labels in the `errand` group,
so a job picks its image by label and does not name it with `container:`:

```yaml
runs-on:
  group: errand
  labels: errand-x64-quark-backend
```

The tag is `latest`. Jobs do not pin a digest.

Jobs run on GitHub-hosted runners until Errand has a cluster off Azure. `AGENTS.md` says how to move them back.

| Image | Labels | Use |
| --- | --- | --- |
| `quark/ci-backend` | `errand-x64-quark-backend`, `errand-arm-quark-backend` | Backend checks, tests and builds: Go, Node, Docker, sqlc, swag, golangci-lint, govulncheck, and the PostgreSQL client, restic, zbarimg, exiftool and livekit-server the tests run |
| `quark/ci-frontend` | `errand-x64-quark-frontend`, `errand-arm-quark-frontend` | Frontend checks and tests, the web build: Flutter, Go, Node, Linux desktop packages, Docker |
| `quark/ci-full` | `errand-x64-quark-full`, `errand-arm-quark-full` | Android and Linux app builds: `ci-backend` and `ci-frontend` together, plus the Android SDK, NDK and Flutter's Android files (amd64 only) |

`ci-frontend` has Go because `make generate/frontend` runs `go run ./cmd/quark openapi`.
Only `ci-full` has Android, so a job that builds the Android app uses it. The Android
emulator test runs on no Errand image: it needs `/dev/kvm`, which those machines lack.

Each label also comes in `small` and `medium` sizes, such as `errand-x64-small-quark-backend`.
`AGENTS.md` says what each size gets and which jobs use it.

The release builds the web app in `ci-frontend`, uploads `internal/server/public`,
and the backend job downloads that directory before GoReleaser. `//go:embed public`
reads it at compile time.

`.github/workflows/ci-image.yml` reads versions from `go.mod`, `pubspec.yaml`,
`.nvmrc`, `android/app/build.gradle.kts`, and the Makefile, and the PostgreSQL client's
from the `postgres` service containers in `.github/workflows/test.yml`. While jobs run on
GitHub-hosted runners, `ci-backend`, `ci-frontend`, and `ci-full` build for
amd64 and arm64 and publish to `ghcr.io/autobutler-org/quark` only on manual
`workflow_dispatch` runs (#5549). The workflow still runs on every pull request
and in the merge queue so the required `ci-image` check reports (and gates
`factory-worker` changes), and `make check/ci-image` verifies each image's
Dockerfile stays on the Ubuntu release `linux/AppImageBuilder.yml` bundles from.

A manual run on `main` publishes `latest`. On any other branch it publishes
`branch-<name>`, with each character a tag cannot hold turned into `-`, and leaves
`latest` alone, so a change can be tried on a runner before it merges:
`gh workflow run ci-image.yml --ref <branch>`. Both also publish the commit's SHA.

## Layers

A new Errand machine pulls the whole image before its first job starts, so the layers are
laid out for that pull:

- **One layer per part.** containerd downloads several layers at once, and it unpacks one
  layer on about one core. Keep big parts apart: the NDK, the rest of the Android SDK,
  Flutter, and Flutter's Android files each have a layer.
- **What changes least comes first.** A changed layer rebuilds every layer after it. Each
  `ARG` sits right above the `RUN` that reads it, for the same reason. A change to
  `common.sh` rebuilds everything.
- **No `chown` or `chmod` of an earlier layer's files.** The layer would hold a second copy
  of each one. `create_runner_user` runs first, and `own` hands over only what a layer wrote.
- **zstd, with unchanged layers reused.** `ci-image.yml` sets both. It reuses the layers of
  `latest`, and on a branch those of that branch's last build. The apt layers therefore
  update only when `ubuntu:22.04`, `common.sh` or the package list does.

## Tools and caches

`RUNNER_TOOL_CACHE` is `/opt/hostedtoolcache`, as on GitHub's own runners. `link_tools` puts
links to the image's Go, Node and (amd64) Flutter there, so `actions/setup-go`,
`actions/setup-node` and `setup-flutter` use them and download nothing when the versions
match. `actions/cache` counts the paths and the compression into a cache's version, so that
directory and `zstd` also let a job on Errand restore what a GitHub-hosted job saved.

## The factory worker

`factory-worker.Dockerfile` is not a runner. It is the image the
[factory](https://github.com/autobutler-org/factory) runs quark's agent sessions
and gate in: `ghcr.io/autobutler-org/factory-worker` plus Flutter at the
`pubspec.yaml` version and the Go tools at the Makefile's pins, installed by the
same `common.sh` functions as the images above. `make build/docker/factory-worker`
builds it for this machine. `ci-image.yml` builds it for amd64 and arm64 on a pull
request that touches it, `common.sh`, `pubspec.yaml` or the Makefile, and on
`main` publishes `ghcr.io/autobutler-org/quark-factory-worker` tagged
`<Flutter version>-<short sha>` and `latest`. `AGENTS.md` (The factory) says how to
move quark onto a new tag.

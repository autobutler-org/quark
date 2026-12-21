# Quark release image. Nothing is compiled here: the GoReleaser tarball for this image's own
# architecture is downloaded, checksum-verified and copied in. Build it with `make build/docker`;
# see docs/container.md for running it.

# Alpine is fine for fetching -- this stage only moves bytes around and none of its layers ship.
FROM alpine:3.25 AS fetch

# Bare semver, no leading "v": [major].[minor].[patch], not v[major].[minor].[patch]
ARG VERSION
# Set by buildx per manifest entry, so this works for a cross-build too.
ARG TARGETARCH
ARG BASE_URL=https://github.com/autobutler-org/quark/releases/download

RUN test -n "$VERSION" || { \
        echo "ERROR: the VERSION build arg is required (bare semver, e.g. 0.36.2)." >&2; \
        echo "  Run \`make build/docker\`, or pass --build-arg VERSION=<x.y.z>." >&2; \
        echo "  Released versions: https://github.com/autobutler-org/quark/releases" >&2; \
        exit 1; }; \
    case "$TARGETARCH" in amd64|arm64) ;; *) \
        echo "ERROR: no Quark release is published for '$TARGETARCH'." >&2; \
        echo "  Build for linux/amd64 or linux/arm64." >&2; \
        exit 1 ;; esac

WORKDIR /fetch
RUN wget -q "$BASE_URL/v$VERSION/quark_${VERSION}_checksums.txt"
RUN wget -q "$BASE_URL/v$VERSION/quark_Linux_$([ "$TARGETARCH" = amd64 ] && echo x86_64 || echo arm64).tar.gz"
# Narrowed to the one tarball we actually downloaded: busybox sha256sum has no
# --ignore-missing, so checking the whole file would fail on the arch we skipped. The empty check
# matters -- piping no lines into `sha256sum -c` can exit 0, which would skip verification
# silently if the checksums file ever changed shape.
RUN line="$(grep " $(ls quark_Linux_*.tar.gz)$" "quark_${VERSION}_checksums.txt")"; \
    test -n "$line" || { echo "ERROR: no checksum line for $(ls quark_Linux_*.tar.gz)." >&2; exit 1; }; \
    echo "$line" | sha256sum -c -
# The whole archive, not `quark lensfun`: GoReleaser writes no entry for the lensfun directory
# itself, and busybox tar only finds a member it is given by exact name (#5192).
RUN tar xzf quark_Linux_*.tar.gz
RUN wget -q https://www.postgresql.org/media/keys/ACCC4CF8.asc -O /fetch/postgresql.asc

# Debian, not alpine: the published binaries are dynamically linked against glibc -- they carry
# PT_INTERP /lib/ld-linux-*.so and need libc.so.6. That is not a GoReleaser misconfiguration;
# CGO_ENABLED=0 is honored (go version -m records it) and the binary comes out dynamic anyway,
# reproducibly, from a plain local build. Under musl they fail at exec with a bare "no such file
# or directory". A glibc base runs them either way, so this stays correct if that ever changes.
FROM debian:13-slim

# ARG does not cross a FROM, so VERSION is re-declared here for the version label.
ARG VERSION

# What GHCR reads to show the repository, description and license on the package page.
LABEL org.opencontainers.image.title="Quark" \
      org.opencontainers.image.description="Your own private cloud, running in your house. Photos, files, documents — all on hardware you own, off servers you don't trust." \
      org.opencontainers.image.source="https://github.com/autobutler-org/quark" \
      org.opencontainers.image.licenses="MIT-0" \
      org.opencontainers.image.version="${VERSION}"

# tzdata: Quark's calendar and backup schedules resolve local times, and slim ships no zoneinfo.
# dcraw, libimage-exiftool-perl: internal/photos reads a RAW photo's embedded preview in pure Go,
# falling back to dcraw or exiftool when needed.
# postgresql-client-19 (PGDG), restic: pkg/backup and quark bundle invoke pg_dump, pg_restore, psql,
# and restic; client-19 matches PostgreSQL 19 servers because pg_dump rejects newer server versions.
# libheif1, libheif-plugin-libde265: internal/photos opens libheif.so to decode HEIC (#4202). Only the
# decoder plugin is installed, and the unversioned name otherwise ships only in libheif-dev.
# There is no ffmpeg and no HEVC encoder (#2378).
COPY --from=fetch /fetch/postgresql.asc /etc/apt/keyrings/postgresql.asc
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates dcraw libheif-plugin-libde265 libheif1 libimage-exiftool-perl restic tzdata \
 && ln -s libheif.so.1 "/usr/lib/$(uname -m)-linux-gnu/libheif.so" \
 && printf 'Types: deb\nURIs: https://apt.postgresql.org/pub/repos/apt\nSuites: trixie-pgdg\nComponents: main\nSigned-By: /etc/apt/keyrings/postgresql.asc\n' \
      > /etc/apt/sources.list.d/pgdg.sources \
 && apt-get update \
 && apt-get install -y --no-install-recommends postgresql-client-19 \
 && rm -rf /var/lib/apt/lists/*

COPY --from=fetch /fetch/quark /usr/local/bin/quark
COPY --from=fetch /fetch/lensfun /usr/local/share/quark/lensfun

# The user has to be named "quark": storageutil.GetDataDir() resolves to /var/lib/quark/data only
# when user.Current().Username == "quark" (pkg/util/storageutil/dir.go). Under any other name the
# state lands in $HOME/quark/data instead, which is not the volume declared below.
RUN useradd --system --user-group --home-dir /var/lib/quark --shell /usr/sbin/nologin quark \
 && mkdir -p /var/lib/quark/data \
 && chown -R quark:quark /var/lib/quark
USER quark

# QUARK_INSECURE: TLS terminates at the ingress in every deployment this image targets. Unset it
# and set HTTPS_PORT to use Quark's own self-signed certificate instead.
ENV PORT=8080 \
    QUARK_INSECURE=true \
    GIN_MODE=release
EXPOSE 8080
# /var/lib/quark is the quark user's home directory and holds data/ (uploaded files, TLS
# certificates, and runtime state) alongside .cache/.
VOLUME /var/lib/quark
# Split so the default is `quark serve` while `docker run <image> version` still reaches the CLI;
# folding "serve" into the ENTRYPOINT makes every other subcommand unreachable.
ENTRYPOINT ["quark"]
CMD ["serve"]

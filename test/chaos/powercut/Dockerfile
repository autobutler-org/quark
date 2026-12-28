# cspell:words ldconfig
# LazyFS, the FUSE file system run.bash cuts the power under (#2517). The powercut
# writer and run.bash are mounted in by `make test/chaos/powercut`, so this image
# only changes when LazyFS does. .github/workflows/powercut-image.yml publishes it
# under a tag made from the content of this file and lazyfs.patch (#5814).
FROM public.ecr.aws/docker/library/ubuntu:24.04 AS build

ARG LAZYFS_COMMIT=fa7d32ee9710d55a7e529ac3c375f6616563c78b

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates cmake g++ git libfmt-dev libfuse3-dev libspdlog-dev make

# lazyfs.patch builds against the distribution's spdlog instead of downloading a
# release tarball at configure time.
COPY lazyfs.patch /tmp/lazyfs.patch
RUN git clone https://github.com/dsrhaslab/lazyfs.git /opt/lazyfs \
    && cd /opt/lazyfs \
    && git checkout "$LAZYFS_COMMIT" \
    && git apply /tmp/lazyfs.patch \
    && cd libs/libpcache && ./build.sh \
    && cd ../../lazyfs && ./build.sh

FROM public.ecr.aws/docker/library/ubuntu:24.04

# Links the published package to this repository.
LABEL org.opencontainers.image.source=https://github.com/autobutler-org/quark

# The package lists go to a tmpfs, so they stay out of the image.
RUN --mount=type=tmpfs,target=/var/lib/apt/lists \
    apt-get update \
    && apt-get install -y --no-install-recommends \
        fuse3 libfmt9 libfuse3-3 libspdlog1.12

COPY --from=build /opt/lazyfs/LICENSE /usr/share/doc/lazyfs/LICENSE
COPY --from=build /opt/lazyfs/libs/libpcache/build/libpcache.so /usr/local/lib/
COPY --from=build /opt/lazyfs/lazyfs/build/lazyfs /usr/local/bin/
# A missing library fails the build here rather than the first mount.
RUN ldconfig && ! ldd /usr/local/bin/lazyfs | grep "not found"

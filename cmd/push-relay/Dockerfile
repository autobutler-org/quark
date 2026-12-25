# cspell:words apns healthz trimpath
# Stateless zero-knowledge APNs wake-ping relay for Quark.
# Build from the repository root:
#   docker build -f cmd/push-relay/Dockerfile -t ghcr.io/autobutler-org/quark-push-relay .

ARG GO_VERSION=1.27.5
FROM golang:${GO_VERSION}-bookworm AS build

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd/push-relay ./cmd/push-relay

ARG TARGETOS=linux
ARG TARGETARCH=amd64
RUN CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} \
    go build -trimpath -ldflags "-s -w" -o /out/push-relay ./cmd/push-relay

FROM debian:13-slim

LABEL org.opencontainers.image.title="Quark Push Relay" \
      org.opencontainers.image.description="Stateless zero-knowledge APNs wake-ping relay for Quark." \
      org.opencontainers.image.source="https://github.com/autobutler-org/quark" \
      org.opencontainers.image.licenses="MIT-0"

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --user-group --no-create-home --shell /usr/sbin/nologin relay

COPY --from=build /out/push-relay /usr/local/bin/push-relay

USER relay
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["push-relay"]

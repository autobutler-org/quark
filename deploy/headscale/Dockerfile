# Headscale with Quark's provisioning service beside it, which runs the headscale command.
FROM golang:1.27-alpine AS provisioning
# v0.70.0 is the last Quark release that carries cmd/provisioning. It needs only Go's standard library.
RUN CGO_ENABLED=0 GOBIN=/out go install github.com/autobutler-org/quark/cmd/provisioning@v0.70.0

FROM headscale/headscale:v0.29.9
COPY --from=provisioning /out/provisioning /ko-app/provisioning

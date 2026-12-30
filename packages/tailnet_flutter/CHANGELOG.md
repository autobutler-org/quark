# Changelog

All notable changes to this package will be documented in this file.

## [0.1.0]

First version meant for use outside Quark. The API may still change before 1.0.

- **Breaking:** `EmbeddedTunnel` is a class you create once and keep, not a set
  of static methods. `isSupported` and `runsOnDeviceNode` are still static.
- **Breaking:** the globals `tunnelProxyCredentials`, `onTunnelUnavailable` and
  `tunnelHealthProbe` are gone. Use `proxyCredentials`, `onUnavailable` and
  `healthProbe` on the tunnel.
- **Breaking:** `TunnelTokenHttpClient` requires `credentials`, and calls
  `onUnavailable` only if you pass one.
- **Breaking:** `TunnelStatus.state` is a `TunnelState`, not a string.
- **Breaking:** `enroll` throws a `TunnelException` with a `TunnelErrorCode`
  where it threw a `StateError`.
- Add `EnrollmentStore`, so an app can keep enrollments somewhere other than the
  default `tunnel.json` files.
- Add `EmbeddedTunnel.watchStatus()`, a stream of status changes, and
  `TunnelStatus.errorCode`.
- Add `openVoice` and `closeVoice`, which carry one UDP port through the tunnel,
  and `carries`, which says whether an address is the proxy.
- Run the node on macOS 13 and newer.
- Run the node on Windows x64. Building there needs a MinGW-w64 `gcc`.
- Check the node when a computer wakes from sleep.
- `enroll` stops the node again when the enrollment cannot be saved.
- Add `LICENSE`, `NOTICE` with the third-party licenses, and a runnable example.

## [0.0.1]

- Extract the embedded node, its loopback proxy, and the build hook from Quark.

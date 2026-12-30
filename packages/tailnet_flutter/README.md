# tailnet_flutter

Puts a tailnet node inside a Flutter app. The device joins a Tailscale or
Headscale network itself, so the user installs no VPN app, and your app reaches
one machine on that network through an HTTP proxy on `127.0.0.1`.

This package is not affiliated with or endorsed by Tailscale Inc.

## Platforms

| Platform       | Node | Notes                                                       |
| -------------- | ---- | ----------------------------------------------------------- |
| Android        | yes  |                                                             |
| iOS            | yes  | Runs while the app does; there is no Network Extension.     |
| Linux          | yes  | x64 and arm64.                                              |
| macOS          | yes  | macOS 13 or newer; arm64 and x64.                           |
| Windows        | yes  | x64.                                                        |
| Web            | no   | A browser cannot run a node.                                |

Where there is no node, `proxyUrl` returns null and the other calls do nothing.
Check `EmbeddedTunnel.runsOnDeviceNode` first.

## Requirements

The build hook compiles the Go library in `cmd/tsnetbridge` during
`flutter build`, so the machine that builds your app needs:

- Go, at the version in `go.mod` or newer, on `PATH`
- for Android, the NDK that Flutter installs with the Android SDK
- for iOS and macOS, Xcode with its command line tools
- for Linux, clang or gcc
- for Windows, a MinGW-w64 `gcc` on `PATH`; cgo cannot use Microsoft's compiler

The first build downloads and compiles the Go modules and is slow.

An Android app also needs `android.permission.INTERNET` in its main manifest.
A sandboxed macOS app needs the `com.apple.security.network.client` and
`com.apple.security.network.server` entitlements.

## Use

Create one `EmbeddedTunnel` and keep it for the life of the app. There is one
native node per process, so a second instance would stop the first one's.

```dart
import 'dart:io';

import 'package:tailnet_flutter/services/tunnel_token_client.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

final tunnel = EmbeddedTunnel();

Future<void> join(String authKey) async {
  try {
    await tunnel.enroll(
      controlUrl: 'https://headscale.example.com',
      authKey: authKey,
      upstream: 'http://100.64.0.1:8080',
      certSha256: '',
    );
  } on TunnelException catch (error) {
    if (error.code == TunnelErrorCode.joinFailed) {
      // Ask for a fresh key.
    }
  }
}

final client = TunnelTokenHttpClient(
  HttpClient(),
  credentials: () => tunnel.proxyCredentials,
  onUnavailable: tunnel.reportUnavailable,
);

Future<HttpClientResponse?> get(String path) async {
  final proxy = await tunnel.proxyUrl(
    'http://100.64.0.1:8080',
    certSha256: '',
  );
  if (proxy == null) return null; // Not enrolled, or the node did not start.
  return (await client.getUrl(Uri.parse('$proxy$path'))).close();
}
```

`enroll` is for the first join. After that the node's own keys are on disk, and
`proxyUrl` or `warm` starts it again without an auth key. `forget` stops it and
deletes the keys. [`example/`](example/) is a whole app that does this.

An app that talks to more than one network passes a `host` to each call. Every
host gets its own node identity, and one runs at a time.

### Every client in the app

`tunnel_token_client.dart` uses `dart:io`, so a web build must not import it.
To cover clients you do not create, such as `Image.network`, wrap the client in
an `HttpOverrides`. It composes with whatever else your override configures:

```dart
class AppHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      TunnelTokenHttpClient(
        super.createHttpClient(context),
        credentials: () => tunnel.proxyCredentials,
        onUnavailable: tunnel.reportUnavailable,
      );
}
```

### Status

`tunnel.watchStatus()` gives the status now and then each change. It reads the
node every two seconds, and only while someone listens. `tunnel.status()` reads
it once. `TunnelState.needsLogin` means the network no longer accepts the
device's key: enroll again with a fresh one.

`TunnelStatus.error` and `TunnelException.message` are text for a log. Branch on
the `TunnelErrorCode`, and write your own copy for the user.

### Coming back to the foreground

Call `tunnel.watchLifecycle` once. A phone suspends the node in the background;
on return this keeps a node that still works and restarts one that does not. On a
computer the same check runs when it wakes from sleep. Set
`tunnel.healthProbe` to a cheap request to your upstream to have "still works"
mean that it answers.

### One UDP port

`openVoice` copies UDP packets between port 41911 on `127.0.0.1` and the same
port on your upstream, until `closeVoice` or until the node stops. The port is
fixed in `cmd/tsnetbridge/voice.go`. The network's rules have to allow it. This
is how [Quark](https://github.com/autobutler-org/quark) reaches a WebRTC server
that offers a loopback address.

### Where enrollments are kept

By default each host's control URL, device name, upstream and certificate pin go
in a `tunnel.json` under the application support directory, readable by the owner
only. Implement `EnrollmentStore` to keep them elsewhere:

```dart
final tunnel = EmbeddedTunnel(enrollmentStore: MySecureStore());
```

The node's private keys are not part of the enrollment. The native library writes
those to its own state directory, which has to be a real one. The auth key is
never saved.

## Security

- The node dials out only. Nothing on the tailnet can open a connection to the
  device.
- The proxy listens on `127.0.0.1` only, and only forwards to the upstream.
- Any app on a phone can reach `127.0.0.1`, so the proxy refuses a request
  without the random token it hands your app on each start, and one whose `Host`
  is not its own address.
- While `openVoice` is on, any app on the device can send UDP packets to port
  41911 of the upstream through it, and to nothing else. The server there has to
  check who is calling.
- Pass `certSha256` with an `https://` upstream to hold it to one certificate.
- The node ignores DNS settings the network pushes.
- The library's log upload to Tailscale is compiled out.

## Troubleshooting

- **"Go is required to build the embedded tailnet"**: install Go. An IDE started
  from the dock may not see your shell's `PATH`; `/usr/local/go/bin` and
  `/opt/homebrew/bin` are also searched.
- **"The Android NDK clang was not provided"**: install the NDK from Android
  Studio's SDK manager.
- **"No MinGW-w64 gcc for the Windows tailnet library"**: run
  `winget install BrechtSanders.WinLibs.POSIX.UCRT` and open a new terminal.
- **403 from the proxy**: the request went out without the token. Send it with a
  `TunnelTokenHttpClient`.
- **502 or 504 with `X-Tailnet-Proxy-Unavailable`**: the node is up, but the
  upstream did not answer over the tailnet.

## Working on the package

The C symbols are `tailnet_*`. The proxy asks for its token in
`X-Tailnet-Proxy-Token`. Go, C, and Dart each name these and the error codes, and
`test/bridge_contract_test.dart` fails when they disagree.

```bash
make test              # Dart and Go tests
make check             # formatting and lint
make generate/notice   # after a go.mod change
make check/publish     # what pub.dev would say; publishes nothing
```

The Go module pins `tailscale.com` to the version Quark's own module uses.
Publishing is tracked in
[#3637](https://github.com/autobutler-org/quark/issues/3637).

## License

[MIT No Attribution](LICENSE). The native library links third-party code under
other licenses, listed in [NOTICE](NOTICE), and an app that ships it has to
reproduce them.

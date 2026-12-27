# tailnet_flutter

An embedded tailnet node for a Flutter app on iOS, Android, Linux, and
Windows. The device joins the tailnet itself and exposes a loopback HTTP proxy.
macOS and web builds link a stub and report the node unavailable.

Quark depends on this package by path. The Go library is `cmd/tsnetbridge`,
built by `hook/build.dart` when the app is built for iOS, Android, Linux, or
Windows (x64, with a MinGW-w64 `gcc` on `PATH`). It has its own `go.mod` (`tailscale.com` pinned to the same version as the repo
root). Moving the package to its own repository and publishing it is the rest
of #3637.

The C symbols are `tailnet_*`. The proxy asks for its per-start token in
`X-Tailnet-Proxy-Token` and marks an answer it wrote itself with
`X-Tailnet-Proxy-Unavailable`. Go, C, and Dart each name these, and
`test/bridge_contract_test.dart` fails when they disagree.

```dart
import 'package:tailnet_flutter/tailnet_flutter.dart';
```

IO code that attaches the proxy token imports
`package:tailnet_flutter/services/tunnel_token_client.dart`. That library uses
`dart:io`, so a web build must not import it.

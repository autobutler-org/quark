/// An on-device tailnet node for iOS, Android, Linux, macOS, and Windows
/// (#1881, #4097, #5676, #5677).
///
/// [EmbeddedTunnel] joins the tailnet and serves a plain HTTP proxy on
/// 127.0.0.1. [TunnelStatus] and [TunnelException] say how that went, and an
/// [EnrollmentStore] decides where enrollments are kept. Web builds
/// get a stub. The proxy token client imports `dart:io`, so
/// IO-only callers import
/// `package:tailnet_flutter/services/tunnel_token_client.dart` themselves.
library;

export 'services/embedded_tunnel.dart';
export 'services/enrollment_store.dart';
export 'services/tunnel_exception.dart';
export 'services/tunnel_status.dart' hide watchTunnelStatus;

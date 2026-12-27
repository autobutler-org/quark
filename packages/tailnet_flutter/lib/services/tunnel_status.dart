/// What the embedded node reports about itself, and a stream of it.
library;

import 'package:flutter/foundation.dart';
import 'package:tailnet_flutter/services/tunnel_exception.dart';

/// Where the node stands with its tailnet.
enum TunnelState {
  /// Not running.
  stopped,

  /// Joining the tailnet.
  starting,

  /// Connected, with the proxy listening.
  running,

  /// The tailnet no longer accepts the node's key. Enroll with a fresh one.
  needsLogin,

  /// The node waits for an administrator to approve it.
  needsMachineAuth,

  /// A backend state this version of the package does not know.
  unknown;

  /// The state the bridge calls [name].
  static TunnelState fromWire(String name) => switch (name) {
    'Stopped' => stopped,
    'Starting' || 'NoState' => starting,
    'Running' => running,
    'NeedsLogin' => needsLogin,
    'NeedsMachineAuth' => needsMachineAuth,
    _ => unknown,
  };
}

/// One report from the node. Two reports that say the same thing are equal.
@immutable
class TunnelStatus {
  /// Creates a status value.
  const TunnelStatus({
    required this.state,
    this.tailnetIPs = const [],
    this.port = 0,
    this.error = '',
    this.errorCode,
  });

  /// Parses the JSON `tailnet_status` returns:
  /// `{state, tailnetIPs, port, error, errorCode}`.
  factory TunnelStatus.fromJson(Map<String, dynamic> json) {
    final error = json['error'] as String? ?? '';
    return TunnelStatus(
      state: TunnelState.fromWire(json['state'] as String? ?? 'Stopped'),
      tailnetIPs: [
        for (final ip in json['tailnetIPs'] as List? ?? const []) ip as String,
      ],
      port: json['port'] as int? ?? 0,
      error: error,
      errorCode: error.isEmpty
          ? null
          : TunnelErrorCode.fromWire(json['errorCode'] as String? ?? ''),
    );
  }

  /// Where the node stands.
  final TunnelState state;

  /// This device's own tailnet addresses.
  final List<String> tailnetIPs;

  /// The proxy port, 0 when it is not listening.
  final int port;

  /// The last failure, empty when there was none.
  ///
  /// Diagnostic text for a log, not copy for a user.
  final String error;

  /// What kind of failure [error] is, null when there was none.
  final TunnelErrorCode? errorCode;

  @override
  bool operator ==(Object other) =>
      other is TunnelStatus &&
      other.state == state &&
      listEquals(other.tailnetIPs, tailnetIPs) &&
      other.port == port &&
      other.error == error &&
      other.errorCode == errorCode;

  @override
  int get hashCode =>
      Object.hash(state, Object.hashAll(tailnetIPs), port, error, errorCode);

  @override
  String toString() =>
      'TunnelStatus(${state.name}, port: $port, tailnetIPs: $tailnetIPs'
      '${error.isEmpty ? '' : ', ${errorCode?.wireName}: $error'})';
}

/// What [read] returns now, then each different answer it gives, asking every
/// [interval] until the listener cancels.
// ponytail: polls, because the bridge has no callback into Dart. Post status
// changes from Go over a native port if two seconds is ever too slow.
Stream<TunnelStatus> watchTunnelStatus(
  Future<TunnelStatus> Function() read, {
  required Duration interval,
}) {
  Stream<TunnelStatus> reports() async* {
    yield* Stream.fromFuture(read());
    yield* Stream<void>.periodic(interval).asyncMap((_) => read());
  }

  return reports().distinct();
}

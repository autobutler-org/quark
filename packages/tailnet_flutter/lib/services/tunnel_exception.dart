/// Why an embedded node did not start, as a code a caller can branch on.
library;

/// The kinds of failure a [TunnelException] or a tunnel status can report.
///
/// The `code` constants in `cmd/tsnetbridge/bridge.go` name the ones the
/// bridge reports.
enum TunnelErrorCode {
  /// The control URL, hostname, upstream, or certificate pin is unusable.
  invalidConfig('invalid_config'),

  /// The node's state directory or its saved enrollment could not be written.
  stateUnavailable('state_unavailable'),

  /// The tailnet refused the node, for example for an auth key already used.
  joinFailed('join_failed'),

  /// The coordination server did not let the node in within a minute.
  joinTimeout('join_timeout'),

  /// The node joined, but its loopback proxy could not listen.
  proxyFailed('proxy_failed'),

  /// Another app on this device holds the voice port.
  voicePortTaken('voice_port_taken'),

  /// The voice port did not open for another reason, such as no running node.
  voiceFailed('voice_failed'),

  /// Another node is already running or starting in this process.
  alreadyRunning('already_running'),

  /// The start was stopped before it finished.
  stopped('stopped'),

  /// Anything this version of the package has no code for.
  unknown('unknown');

  const TunnelErrorCode(this.wireName);

  /// The name the bridge's JSON uses.
  final String wireName;

  /// The code named [wireName], or [unknown] when there is none.
  static TunnelErrorCode fromWire(String wireName) => values.firstWhere(
    (code) => code.wireName == wireName,
    orElse: () => unknown,
  );
}

/// Thrown when the embedded node, or its voice port, does not start.
class TunnelException implements Exception {
  /// Creates an exception with [code] and a diagnostic [message].
  const TunnelException(this.code, this.message);

  /// What kind of failure this is.
  final TunnelErrorCode code;

  /// Diagnostic text for a log, not copy for a user.
  final String message;

  @override
  String toString() => 'TunnelException(${code.wireName}): $message';
}

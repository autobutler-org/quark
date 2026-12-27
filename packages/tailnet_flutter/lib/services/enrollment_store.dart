/// Where the package keeps what it needs to start an enrolled node again.
library;

import 'package:flutter/foundation.dart';

/// Saved enrollment for one host's tailnet node.
///
/// The auth key is not stored here: it is single-use, and the node state on
/// disk is what a later start rejoins with.
@immutable
class TunnelConfig {
  /// Creates an enrollment.
  const TunnelConfig({
    required this.controlUrl,
    required this.hostname,
    required this.upstream,
    this.certSha256 = '',
  });

  /// Reads what [toJson] wrote. A missing field is empty.
  factory TunnelConfig.fromJson(Map<String, dynamic> json) => TunnelConfig(
    controlUrl: json['controlUrl'] as String? ?? '',
    hostname: json['hostname'] as String? ?? '',
    upstream: json['upstream'] as String? ?? '',
    certSha256: json['certSha256'] as String? ?? '',
  );

  /// The coordination server the node joined through.
  final String controlUrl;

  /// This device's name on the tailnet.
  final String hostname;

  /// The address the proxy forwards to.
  final String upstream;

  /// The hex SHA-256 of the certificate an https [upstream] must present, or
  /// empty when none is pinned (#5655).
  final String certSha256;

  /// This enrollment with each non-empty argument in place of its own value.
  TunnelConfig updated({
    String hostname = '',
    String upstream = '',
    String certSha256 = '',
  }) => TunnelConfig(
    controlUrl: controlUrl,
    hostname: hostname.isEmpty ? this.hostname : hostname,
    upstream: upstream.isEmpty ? this.upstream : upstream,
    certSha256: certSha256.isEmpty ? this.certSha256 : certSha256,
  );

  /// The JSON form, for a store to write.
  Map<String, String> toJson() => {
    'controlUrl': controlUrl,
    'hostname': hostname,
    'upstream': upstream,
    'certSha256': certSha256,
  };

  @override
  bool operator ==(Object other) =>
      other is TunnelConfig &&
      other.controlUrl == controlUrl &&
      other.hostname == hostname &&
      other.upstream == upstream &&
      other.certSha256 == certSha256;

  @override
  int get hashCode => Object.hash(controlUrl, hostname, upstream, certSha256);
}

/// Keeps one [TunnelConfig] per host.
///
/// Pass one to `EmbeddedTunnel` to keep enrollments in secure storage, a
/// database, or anywhere else. The default writes a `tunnel.json` per host
/// under the application support directory. The node's own keys are not part of
/// this: the native library writes those to its state directory itself.
///
/// The tunnel makes one call at a time. An error thrown from [write] during an
/// enrollment stops the node again.
abstract interface class EnrollmentStore {
  /// The enrollment saved for [host], or null when there is none or it cannot
  /// be understood.
  Future<TunnelConfig?> read(String host);

  /// Saves [config] for [host], replacing any earlier one.
  Future<void> write(String host, TunnelConfig config);

  /// Deletes the enrollment for [host]. Nothing saved is not an error.
  Future<void> delete(String host);

  /// Deletes every enrollment.
  Future<void> clear();
}

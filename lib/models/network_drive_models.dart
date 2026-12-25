import 'package:flutter/foundation.dart';

/// One server a network drive can connect to, from
/// `GET /api/v0/webdav/info` (#5442).
@immutable
class NetworkDriveAddress {
  /// Creates a server address entry.
  const NetworkDriveAddress({
    required this.kind,
    required this.label,
    required this.origin,
  });

  /// Decodes one entry of the response's `addresses`.
  factory NetworkDriveAddress.fromJson(Map<String, dynamic> json) {
    return NetworkDriveAddress(
      kind: json['kind'] as String? ?? 'local',
      label: json['label'] as String? ?? 'Home Wi-Fi',
      origin: json['origin'] as String? ?? '',
    );
  }

  /// `"local"` (the `.local` name), `"lan"` (an IP address at home), or
  /// `"remote"` (remote access).
  final String kind;

  /// Plain-words name of the network, such as "Home Wi-Fi".
  final String label;

  /// The `https://` server address with no path.
  final String origin;
}

/// What `GET /api/v0/webdav/info` returns for the Network drive section of
/// Settings (#5442): whether an admin has turned the drive on, who the caller
/// signs in as, where the drive is reached, and the attached USB drives.
@immutable
class NetworkDriveInfo {
  /// Creates the setup info.
  const NetworkDriveInfo({
    required this.enabled,
    required this.username,
    required this.filesPath,
    required this.addresses,
    required this.driveSerials,
  });

  /// Decodes the JSON response from `GET /api/v0/webdav/info`.
  factory NetworkDriveInfo.fromJson(Map<String, dynamic> json) {
    return NetworkDriveInfo(
      enabled: json['enabled'] as bool? ?? false,
      username: json['username'] as String? ?? '',
      filesPath: json['filesPath'] as String? ?? '/dav/files/',
      addresses: (json['addresses'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(NetworkDriveAddress.fromJson)
          .where((a) => a.origin.isNotEmpty)
          .toList(growable: false),
      driveSerials: (json['drives'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((d) => d['serial'] as String? ?? '')
          .where((serial) => serial.isNotEmpty)
          .toList(growable: false),
    );
  }

  /// Whether an admin has turned the network drive on.
  final bool enabled;

  /// The name the caller signs in to the drive with.
  final String username;

  /// The internal drive's path on the server, `/dav/files/`.
  final String filesPath;

  /// The servers to connect to: home Wi-Fi, an IP address at home, and remote
  /// access when it is connected.
  final List<NetworkDriveAddress> addresses;

  /// Serial of each attached USB drive, which has an address of its own.
  final List<String> driveSerials;

  /// A copy with [enabled] replaced, for after an admin flips the switch.
  NetworkDriveInfo withEnabled(bool enabled) => NetworkDriveInfo(
    enabled: enabled,
    username: username,
    filesPath: filesPath,
    addresses: addresses,
    driveSerials: driveSerials,
  );
}

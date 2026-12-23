import 'package:flutter/foundation.dart';

/// The lightweight overview returned by `GET /api/v0/settings/summary` (#5170)
/// for the Settings hub's summary card and live row status lines.
///
/// Health and disk space are returned for every signed-in account. Admin-only
/// fields ([pendingRequests], [activeUsers], [protectionLevel], [updateState],
/// [stagedVersion]) are populated only for admins.
@immutable
class SettingsSummary {
  /// Creates a settings summary.
  const SettingsSummary({
    required this.healthy,
    this.alerts = const [],
    this.diskFreeBytes = 0,
    this.diskTotalBytes = 0,
    this.pendingRequests = 0,
    this.activeUsers = 0,
    this.protectionLevel = '',
    this.updateState = '',
    this.stagedVersion = '',
  });

  /// Parses the JSON object returned by `GET /api/v0/settings/summary`.
  factory SettingsSummary.fromJson(Map<String, dynamic> json) {
    return SettingsSummary(
      healthy: json['healthy'] as bool? ?? true,
      alerts:
          (json['alerts'] as List<dynamic>?)?.whereType<String>().toList(
            growable: false,
          ) ??
          const [],
      diskFreeBytes: (json['diskFreeBytes'] as num?)?.toInt() ?? 0,
      diskTotalBytes: (json['diskTotalBytes'] as num?)?.toInt() ?? 0,
      pendingRequests: (json['pendingRequests'] as num?)?.toInt() ?? 0,
      activeUsers: (json['activeUsers'] as num?)?.toInt() ?? 0,
      protectionLevel: json['protectionLevel'] as String? ?? '',
      updateState: json['updateState'] as String? ?? '',
      stagedVersion: json['stagedVersion'] as String? ?? '',
    );
  }

  /// Whether the Quark's health checks are currently clear.
  final bool healthy;

  /// Active health alert messages; empty when healthy.
  final List<String> alerts;

  /// Free space on the primary disk in bytes.
  final int diskFreeBytes;

  /// Total size of the primary disk in bytes.
  final int diskTotalBytes;

  /// Number of pending account requests waiting for admin approval.
  final int pendingRequests;

  /// Number of active accounts on this Quark.
  final int activeUsers;

  /// Overall backup protection level: `protected`, `basic`, `unprotected`, or
  /// empty when unavailable.
  final String protectionLevel;

  /// Automatic-update state (`up_to_date`, `staged`, `checking`, `disabled`,
  /// `rolled_back`, `failed`, `deferred`), or empty when unavailable.
  final String updateState;

  /// Version staged to install on restart when [updateState] is `staged`.
  final String stagedVersion;
}

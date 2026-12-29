import 'package:flutter/foundation.dart';

/// The lifecycle phase reported by `GET /api/v1/updates/status` (#3113).
enum UpdatePhase {
  /// Automatic updates cannot be managed on this device.
  unavailable,

  /// No update check has run yet or automatic updates are off.
  idle,

  /// Quark is currently checking for or downloading an update.
  checking,

  /// An update waited or deferred because uploads or other tasks were running.
  deferred,

  /// A newer version is downloaded and ready to finish when the device restarts.
  staged,

  /// Quark checked and confirmed it is already running the latest version.
  upToDate,

  /// The previous update failed to start cleanly and Quark returned to the
  /// prior version.
  rolledBack,

  /// The last update check or download failed and is backing off.
  failed,

  /// A phase name from a newer Quark that this app build does not recognize.
  unknown;

  /// Parses the backend wire value (`"up_to_date"`, `"rolled_back"`, etc.).
  static UpdatePhase parse(String? raw) => switch (raw) {
    'unavailable' => UpdatePhase.unavailable,
    'idle' => UpdatePhase.idle,
    'checking' => UpdatePhase.checking,
    'deferred' => UpdatePhase.deferred,
    'staged' => UpdatePhase.staged,
    'up_to_date' => UpdatePhase.upToDate,
    'rolled_back' => UpdatePhase.rolledBack,
    'failed' => UpdatePhase.failed,
    _ => UpdatePhase.unknown,
  };
}

/// Snapshot of automatic Quark update settings and status from
/// `GET /api/v1/updates/status` and `PUT /api/v1/updates/settings` (#3113).
@immutable
class UpdateStatus {
  /// Creates an update status snapshot.
  const UpdateStatus({
    required this.available,
    required this.enabled,
    required this.quietHour,
    required this.state,
    required this.message,
    required this.installedVersion,
    this.timeZone,
    this.reason,
    this.stagedVersion,
    this.lastGoodVersion,
    this.lastGoodVerifiedAt,
    this.rolledBack = false,
    this.lastCheckedAt,
    this.nextRetryAt,
    this.consecutiveFailures = 0,
    this.busy = false,
  });

  /// Default quiet hour (3:00 AM) matching the backend default.
  static const int defaultQuietHour = 3;

  /// Whether automatic updates can be managed on this Quark.
  final bool available;

  /// Machine-readable reason when [available] is false (`"unsupported_os"`,
  /// `"not_service"`, `"ota_not_configured"`), or null when available.
  final String? reason;

  /// Whether automatic updates are turned on.
  final bool enabled;

  /// Hour of day (0–23) in [timeZone] when automatic updates run.
  final int quietHour;

  /// The IANA zone [quietHour] is in. Empty when none is stored, which runs in
  /// UTC. Null from a Quark older than #5931, which never restarts the device
  /// by itself.
  final String? timeZone;

  /// Current update phase.
  final UpdatePhase state;

  /// Plain-language status summary from the Quark.
  final String message;

  /// Currently running Quark version label.
  final String installedVersion;

  /// Newer version staged and ready to finish when the device restarts, or
  /// null.
  final String? stagedVersion;

  /// Last version verified healthy after an update, or null.
  final String? lastGoodVersion;

  /// When [lastGoodVersion] was verified healthy, or null.
  final DateTime? lastGoodVerifiedAt;

  /// Whether a failed release triggered an automatic return to the prior
  /// version.
  final bool rolledBack;

  /// When Quark last checked for updates, or null.
  final DateTime? lastCheckedAt;

  /// When Quark will try again after a failed attempt, or null.
  final DateTime? nextRetryAt;

  /// Number of consecutive failed update attempts.
  final int consecutiveFailures;

  /// Whether uploads, backups, or other background tasks are currently active.
  final bool busy;

  /// Parses the JSON object returned by the `/api/v1/updates/*` endpoints.
  factory UpdateStatus.fromJson(Map<String, dynamic> json) {
    final rawHour = (json['quietHour'] as num?)?.toInt();
    final quietHour = rawHour != null && rawHour >= 0 && rawHour <= 23
        ? rawHour
        : defaultQuietHour;
    return UpdateStatus(
      available: json['available'] == true,
      reason: _nonEmpty(json['reason']),
      enabled: json['enabled'] == true,
      quietHour: quietHour,
      timeZone: json['timeZone'] as String?,
      state: UpdatePhase.parse(json['state'] as String?),
      message: (json['message'] as String?) ?? '',
      installedVersion: (json['installedVersion'] as String?) ?? '',
      stagedVersion: _nonEmpty(json['stagedVersion']),
      lastGoodVersion: _nonEmpty(json['lastGoodVersion']),
      lastGoodVerifiedAt: _parseTime(json['lastGoodVerifiedAt']),
      rolledBack: json['rolledBack'] == true,
      lastCheckedAt: _parseTime(json['lastCheckedAt']),
      nextRetryAt: _parseTime(json['nextRetryAt']),
      consecutiveFailures: (json['consecutiveFailures'] as num?)?.toInt() ?? 0,
      busy: json['busy'] == true,
    );
  }
}

String? _nonEmpty(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

DateTime? _parseTime(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

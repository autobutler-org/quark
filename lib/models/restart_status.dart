import 'package:flutter/foundation.dart';

/// Whether the Quark can restart itself from Settings (#4019).
@immutable
class RestartStatus {
  /// Creates a status.
  const RestartStatus({required this.available, this.reason = ''});

  /// Reads `GET /api/v1/admin/restart`.
  factory RestartStatus.fromJson(Map<String, dynamic> json) => RestartStatus(
    available: json['available'] as bool? ?? false,
    reason: json['reason'] as String? ?? '',
  );

  /// Nothing is known to start the Quark again after it exits: it is not the
  /// installed service and `QUARK_RESTART_SUPERVISED` is not set.
  static const String notSupervised = 'not_supervised';

  /// Multi-instance mode disables single-instance restarts in favor of
  /// orchestrator-managed container restarts (#2969).
  static const String multiInstance = 'multi_instance';

  /// Whether a restart will bring the Quark back.
  final bool available;

  /// Why not, as the Quark's code, when [available] is false. Empty otherwise.
  final String reason;

  /// Whether restarting is disabled specifically by multi-instance mode.
  bool get isMultiInstanceUnavailable => !available && reason == multiInstance;
}

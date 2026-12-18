import 'package:flutter/foundation.dart';

/// Availability state reported for a Quark feature or underlying check.
enum FeatureHealthStatus {
  /// The capability or check is working as expected.
  ok,

  /// The capability works with reduced behavior or a timed-out check.
  degraded,

  /// The capability cannot run until the missing requirement is resolved.
  unavailable,
}

/// How an operator can resolve a degraded or unavailable check.
@immutable
class FeatureFixItem {
  /// Creates a fix description with an optional shell [command] and [url].
  const FeatureFixItem({required this.summary, this.command, this.url});

  /// Short plain-English action summary (for example, "Install restic").
  final String summary;

  /// Optional host command the operator can copy and run.
  final String? command;

  /// Optional documentation URL.
  final String? url;
}

/// One diagnostic check backing one or more Quark features.
@immutable
class FeatureCheckItem {
  /// Creates a check entry identified by [id].
  const FeatureCheckItem({
    required this.id,
    required this.name,
    required this.status,
    required this.detail,
    this.fix,
  });

  /// Stable check identifier referenced by [FeatureCapabilityItem.checkIds].
  final String id;

  /// Human-readable check name.
  final String name;

  /// Result status of this check.
  final FeatureHealthStatus status;

  /// Diagnostic detail explaining what was found or why it failed.
  final String detail;

  /// Optional remediation instructions when [status] is not ok.
  final FeatureFixItem? fix;
}

/// One user-facing capability reported by the Quark.
@immutable
class FeatureCapabilityItem {
  /// Creates a feature capability item.
  const FeatureCapabilityItem({
    required this.id,
    required this.name,
    required this.description,
    required this.status,
    required this.impact,
    required this.checkIds,
  });

  /// Stable capability identifier (for example, `video.thumbnails`).
  final String id;

  /// Plain-English capability name shown in the UI.
  final String name;

  /// Plain-English description of what this capability does.
  final String description;

  /// Derived status of the capability (worst status of its checks, or ok when
  /// [checkIds] is empty).
  final FeatureHealthStatus status;

  /// Plain-English explanation of what happens when the capability is degraded
  /// or unavailable.
  final String impact;

  /// Check identifiers that back this capability.
  final List<String> checkIds;
}

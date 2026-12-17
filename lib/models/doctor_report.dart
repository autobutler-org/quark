import 'package:quark_widgets/quark_widgets.dart';

/// Availability status reported by `GET /api/v0/doctor`.
enum DoctorStatus {
  /// The capability or check is working.
  ok,

  /// The capability works with reduced behavior.
  degraded,

  /// The capability cannot run until its missing requirement is installed.
  unavailable;

  /// Parses a wire status string, folding unknown values into [unavailable].
  static DoctorStatus fromWire(String? raw) {
    switch (raw) {
      case 'ok':
        return DoctorStatus.ok;
      case 'degraded':
        return DoctorStatus.degraded;
      default:
        return DoctorStatus.unavailable;
    }
  }

  /// Maps this app model status to the package widget's [FeatureHealthStatus].
  FeatureHealthStatus toWidgetStatus() {
    switch (this) {
      case DoctorStatus.ok:
        return FeatureHealthStatus.ok;
      case DoctorStatus.degraded:
        return FeatureHealthStatus.degraded;
      case DoctorStatus.unavailable:
        return FeatureHealthStatus.unavailable;
    }
  }
}

/// Remediation instructions for a degraded or unavailable check.
class DoctorFix {
  /// Creates a [DoctorFix].
  const DoctorFix({required this.summary, this.command, this.url});

  /// Parses a [DoctorFix] from JSON.
  factory DoctorFix.fromJson(Map<String, dynamic> json) {
    return DoctorFix(
      summary: json['summary'] as String? ?? '',
      command: json['command'] as String?,
      url: json['url'] as String?,
    );
  }

  /// Plain-English fix summary.
  final String summary;

  /// Optional shell command to copy and run on the host.
  final String? command;

  /// Optional documentation URL.
  final String? url;

  /// Converts to [FeatureFixItem] for `QuarkFeaturesSection`.
  FeatureFixItem toWidgetItem() =>
      FeatureFixItem(summary: summary, command: command, url: url);
}

/// One host check returned by `GET /api/v0/doctor`.
class DoctorCheck {
  /// Creates a [DoctorCheck].
  const DoctorCheck({
    required this.id,
    required this.name,
    required this.kind,
    required this.status,
    required this.detail,
    this.fix,
  });

  /// Parses a [DoctorCheck] from JSON without assuming a fixed set of IDs.
  factory DoctorCheck.fromJson(Map<String, dynamic> json) {
    final fixRaw = json['fix'];
    return DoctorCheck(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      kind: json['kind'] as String? ?? '',
      status: DoctorStatus.fromWire(json['status'] as String?),
      detail: json['detail'] as String? ?? '',
      fix: fixRaw is Map<String, dynamic> ? DoctorFix.fromJson(fixRaw) : null,
    );
  }

  /// Stable check identifier referenced by [DoctorFeature.checks].
  final String id;

  /// Human-readable check name.
  final String name;

  /// Wire kind string (`binary`, `platform`, `probe`, `config`, or future kinds).
  final String kind;

  /// Result status of the check.
  final DoctorStatus status;

  /// Diagnostic detail string.
  final String detail;

  /// Optional remediation instructions when [status] is not ok.
  final DoctorFix? fix;

  /// Converts to [FeatureCheckItem] for `QuarkFeaturesSection`.
  FeatureCheckItem toWidgetItem() => FeatureCheckItem(
    id: id,
    name: name,
    status: status.toWidgetStatus(),
    detail: detail,
    fix: fix?.toWidgetItem(),
  );
}

/// One user-facing capability reported by `GET /api/v0/doctor`.
class DoctorFeature {
  /// Creates a [DoctorFeature].
  const DoctorFeature({
    required this.id,
    required this.name,
    required this.description,
    required this.status,
    required this.impact,
    required this.checks,
  });

  /// Parses a [DoctorFeature] from JSON.
  factory DoctorFeature.fromJson(Map<String, dynamic> json) {
    return DoctorFeature(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      description: json['description'] as String? ?? '',
      status: DoctorStatus.fromWire(json['status'] as String?),
      impact: json['impact'] as String? ?? '',
      checks:
          (json['checks'] as List<dynamic>?)?.whereType<String>().toList(
            growable: false,
          ) ??
          const [],
    );
  }

  /// Stable capability identifier (for example, `video.thumbnails`).
  final String id;

  /// Plain-English feature name.
  final String name;

  /// Plain-English description of what this feature does.
  final String description;

  /// Derived feature status.
  final DoctorStatus status;

  /// Plain-English impact when degraded or unavailable.
  final String impact;

  /// Backing check identifiers. Empty when implemented natively.
  final List<String> checks;

  /// Converts to [FeatureCapabilityItem] for `QuarkFeaturesSection`.
  FeatureCapabilityItem toWidgetItem() => FeatureCapabilityItem(
    id: id,
    name: name,
    description: description,
    status: status.toWidgetStatus(),
    impact: impact,
    checkIds: checks,
  );
}

/// Counts of features by status in a [DoctorReport].
class DoctorSummary {
  /// Creates a [DoctorSummary].
  const DoctorSummary({
    required this.ok,
    required this.degraded,
    required this.unavailable,
  });

  /// Parses a [DoctorSummary] from JSON.
  factory DoctorSummary.fromJson(Map<String, dynamic> json) {
    return DoctorSummary(
      ok: (json['ok'] as num?)?.toInt() ?? 0,
      degraded: (json['degraded'] as num?)?.toInt() ?? 0,
      unavailable: (json['unavailable'] as num?)?.toInt() ?? 0,
    );
  }

  /// Count of working features.
  final int ok;

  /// Count of degraded features.
  final int degraded;

  /// Count of unavailable features.
  final int unavailable;
}

/// Complete capability diagnostic report returned by `GET /api/v0/doctor`.
class DoctorReport {
  /// Creates a [DoctorReport].
  const DoctorReport({
    required this.checkedAt,
    required this.summary,
    required this.features,
    required this.checks,
  });

  /// Parses a [DoctorReport] from JSON.
  factory DoctorReport.fromJson(Map<String, dynamic> json) {
    final checkedAtRaw = json['checkedAt'] as String?;
    final parsedTime = checkedAtRaw != null
        ? DateTime.tryParse(checkedAtRaw)
        : null;
    final summaryRaw = json['summary'];
    final featuresRaw = json['features'] as List<dynamic>?;
    final checksRaw = json['checks'] as List<dynamic>?;

    return DoctorReport(
      checkedAt: parsedTime,
      summary: summaryRaw is Map<String, dynamic>
          ? DoctorSummary.fromJson(summaryRaw)
          : const DoctorSummary(ok: 0, degraded: 0, unavailable: 0),
      features:
          featuresRaw
              ?.whereType<Map<String, dynamic>>()
              .map(DoctorFeature.fromJson)
              .toList(growable: false) ??
          const [],
      checks:
          checksRaw
              ?.whereType<Map<String, dynamic>>()
              .map(DoctorCheck.fromJson)
              .toList(growable: false) ??
          const [],
    );
  }

  /// When the Quark last probed its host capabilities, or null if absent.
  final DateTime? checkedAt;

  /// Feature counts by status.
  final DoctorSummary summary;

  /// User-facing capabilities reported by the Quark.
  final List<DoctorFeature> features;

  /// Underlying diagnostic checks referenced by [features].
  final List<DoctorCheck> checks;

  /// Maps [features] into widget items for `QuarkFeaturesSection`.
  List<FeatureCapabilityItem> toFeatureItems() =>
      features.map((f) => f.toWidgetItem()).toList(growable: false);

  /// Maps [checks] into widget items for `QuarkFeaturesSection`.
  List<FeatureCheckItem> toCheckItems() =>
      checks.map((c) => c.toWidgetItem()).toList(growable: false);
}

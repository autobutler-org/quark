import 'package:material_ui/material_ui.dart';
import 'package:quark/models/doctor_report.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/health_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/health/health_severity.dart';
import 'package:quark/widgets/health/metric_card.dart';
import 'package:quark/widgets/health/status_banner.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Body of the health page: no host, spinner, error, or the metric list.
class HealthBody extends StatelessWidget {
  const HealthBody({
    required this.status,
    required this.error,
    required this.isInitialLoad,
    required this.onRetry,
    required this.onManageHosts,
    this.doctorReport,
    this.isRecheckingFeatures = false,
    this.workingFeaturesExpanded = false,
    this.onRecheckFeatures,
    this.onToggleWorkingFeatures,
    this.onCopyFixCommand,
    this.clipboardUnavailableReason,
    super.key,
  });

  final HealthStatus? status;

  /// The thrown object, not its message — the render decides whether it means
  /// "your Quark is unreachable" or "the request failed" (#1637).
  final Object? error;
  final bool isInitialLoad;
  final VoidCallback onRetry;
  final VoidCallback onManageHosts;

  /// Optional capability report from `GET /api/v1/doctor`. When null (such as
  /// on an older backend that returns 404), the Features section is hidden.
  final DoctorReport? doctorReport;

  /// Whether a manual Re-check of host capabilities is currently in flight.
  final bool isRecheckingFeatures;

  /// Whether the working features list inside Features is expanded.
  final bool workingFeaturesExpanded;

  /// Triggered when the user taps **Re-check** in the Features section.
  final VoidCallback? onRecheckFeatures;

  /// Triggered when the user expands or collapses working features.
  final VoidCallback? onToggleWorkingFeatures;

  /// Triggered when the user copies a remediation command.
  final Future<void> Function(String command)? onCopyFixCommand;

  /// Reason clipboard copying is unavailable, forwarded to the copy button.
  final String? clipboardUnavailableReason;

  @override
  Widget build(BuildContext context) {
    if (AppSettings.instance.activeHost == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'No backend host configured.\nAdd one in Settings.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    if (isInitialLoad) {
      return const Center(child: QuarkLoader());
    }

    final error = this.error;
    if (error != null) {
      if (isQuarkUnreachableError(error)) {
        return QuarkDisconnectedView(
          hostAddress: AppSettings.instance.activeHost,
          onRetry: onRetry,
          onManageHosts: onManageHosts,
        );
      }
      return EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: Errors.somethingWentWrong,
        subtext: Errors.message(error, 'load health info'),
        action: FilledButton.icon(
          onPressed: onRetry,
          icon: const Icon(QuarkIcons.refresh),
          label: const Text('Retry'),
        ),
      );
    }

    final status = this.status;
    if (status == null) return const SizedBox.shrink();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        StatusBanner(
          severity: overallHealthSeverity(status),
          alerts: status.alerts,
        ),
        const SizedBox(height: 16),
        QuarkSection(
          title: 'System',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MetricCard(
                label: 'CPU',
                icon: QuarkIcons.cpu,
                value: status.cpuPercent,
                unit: '%',
                criticalThreshold: healthCpuCriticalPercent,
                detail: status.cpuCorePercents.isNotEmpty
                    ? '${(status.cpuPercent / 100 * status.cpuCorePercents.length).toStringAsFixed(1)} of ${status.cpuCorePercents.length} cores'
                    : null,
                corePercents: status.cpuCorePercents.isNotEmpty
                    ? status.cpuCorePercents
                    : null,
              ),
              const SizedBox(height: 8),
              MetricCard(
                label: 'Memory',
                icon: QuarkIcons.memory,
                value: status.memPercent,
                unit: '%',
                criticalThreshold: healthMemoryCriticalPercent,
                detail:
                    '${StorageDevice.formatBytes(status.memUsedBytes)} used of ${StorageDevice.formatBytes(status.memTotalBytes)}',
              ),
              const SizedBox(height: 8),
              MetricCard(
                label: 'Disk',
                icon: QuarkIcons.disc_full,
                value: status.diskPercent,
                unit: '%',
                criticalThreshold: healthDiskCriticalPercent,
                // Same whole-disk scope the Files footer states (#2024). Without it
                // this line and Devices read as two different disks (#2011).
                detail:
                    '${StorageDevice.formatBytes(status.diskUsedBytes)} used of ${StorageDevice.formatBytes(status.diskTotalBytes)} · whole disk, including system software',
              ),
              if (status.temperatureCelsius > 0) ...[
                const SizedBox(height: 8),
                MetricCard(
                  label: 'Temperature',
                  icon: QuarkIcons.thermostat,
                  value: status.temperatureCelsius,
                  unit: '°C',
                  criticalThreshold: healthTemperatureCriticalCelsius,
                  maxValue: 100,
                ),
              ],
            ],
          ),
        ),
        if (doctorReport case final report?) ...[
          const SizedBox(height: 24),
          QuarkFeaturesSection(
            features: report.toFeatureItems(),
            checks: report.toCheckItems(),
            checkedAt: report.checkedAt,
            isRechecking: isRecheckingFeatures,
            onRecheck: onRecheckFeatures,
            onCopyCommand: onCopyFixCommand,
            clipboardUnavailableReason: clipboardUnavailableReason,
            workingExpanded: workingFeaturesExpanded,
            onToggleWorking: onToggleWorkingFeatures,
          ),
        ],
      ],
    );
  }
}

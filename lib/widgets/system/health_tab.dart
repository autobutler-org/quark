import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/models/doctor_report.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/doctor_service.dart';
import 'package:quark/services/health_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/health/health_body.dart';

/// The Quark admin page's Health tab: the Quark's live device metrics and
/// host feature availability, refreshed every 15 seconds while on screen.
class HealthTab extends StatefulWidget {
  const HealthTab({
    this.onRefreshingChanged,
    this.fetchHealth = HealthService.getHealth,
    this.fetchDoctor = DoctorService.getDoctor,
    super.key,
  });

  /// Called with whether a refresh is in flight whenever that changes, so
  /// the page's app bar can show it.
  final ValueChanged<bool>? onRefreshingChanged;

  /// Fetches live host metrics. Overridable in tests.
  final Future<HealthStatus> Function() fetchHealth;

  /// Fetches host feature capabilities. Overridable in tests.
  final Future<DoctorReport?> Function({bool refresh}) fetchDoctor;

  @override
  State<HealthTab> createState() => _HealthTabState();
}

class _HealthTabState extends State<HealthTab>
    with WidgetsBindingObserver, AutoRefreshMixin {
  HealthStatus? _status;
  DoctorReport? _doctorReport;
  bool _isRecheckingFeatures = false;
  bool _workingFeaturesExpanded = false;

  /// The thrown object, not its message — the render decides whether it means
  /// "your Quark is unreachable" or "the request failed" (#1637).
  Object? _error;

  @override
  Duration? get refreshInterval => const Duration(seconds: 15);

  @override
  void didChangeRefreshing() => widget.onRefreshingChanged?.call(isRefreshing);

  Future<DoctorReport?> _loadDoctor({required bool forceRefresh}) async {
    try {
      return await widget.fetchDoctor(refresh: forceRefresh);
    } on ApiException catch (e) {
      if (e.statusCode == 404) {
        return null;
      }
      debugPrint('[health_tab.dart] Doctor error: $e');
      return _doctorReport;
    } catch (e) {
      debugPrint('[health_tab.dart] Doctor error: $e');
      return _doctorReport;
    }
  }

  @override
  Future<void> refresh() async {
    if (AppSettings.instance.activeHost == null) {
      setState(() {
        _status = null;
        _doctorReport = null;
        _error = null;
      });
      return;
    }
    try {
      final status = await widget.fetchHealth();
      final report = await _loadDoctor(forceRefresh: false);
      if (!mounted) return;
      setState(() {
        _status = status;
        _doctorReport = report;
        _error = null;
      });
    } catch (e) {
      debugPrint('[health_tab.dart] Error: $e');
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  Future<void> _recheckFeatures() async {
    if (_isRecheckingFeatures || AppSettings.instance.activeHost == null) {
      return;
    }
    setState(() => _isRecheckingFeatures = true);
    final report = await _loadDoctor(forceRefresh: true);
    if (!mounted) return;
    setState(() {
      _doctorReport = report;
      _isRecheckingFeatures = false;
    });
  }

  void _toggleWorkingFeatures() {
    setState(() => _workingFeaturesExpanded = !_workingFeaturesExpanded);
  }

  @override
  Widget build(BuildContext context) {
    return HealthBody(
      status: _status,
      error: _error,
      isInitialLoad: isInitialLoad,
      onRetry: manualRefresh,
      onManageHosts: () =>
          context.go(AppRoutes.settingsTab(SettingsTab.general)),
      doctorReport: _doctorReport,
      isRecheckingFeatures: _isRecheckingFeatures,
      workingFeaturesExpanded: _workingFeaturesExpanded,
      onRecheckFeatures: _recheckFeatures,
      onToggleWorkingFeatures: _toggleWorkingFeatures,
      onCopyFixCommand: (command) =>
          copyToClipboard(context, command, message: 'Command copied'),
      clipboardUnavailableReason: clipboardUnavailableReason,
    );
  }
}

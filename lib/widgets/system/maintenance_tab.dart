import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/feature_flags_controller.dart';
import 'package:quark/pages/settings_page.dart'
    show buildVersionLabel, releaseNotesUrl, shortGitSha;
import 'package:quark/router.dart';
import 'package:quark/models/bluetooth_status.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/bluetooth_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/settings_updates_tab.dart';
import 'package:quark/widgets/system/beta_features_list.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Settings' Maintenance section (#4152), which took in Settings'
/// Updates and Features tabs: the Quark's version, keeping it running, the
/// beta features (#2542) and, last, resetting it (#4151), laid out by
/// [SettingsUpdatesTab].
///
/// It reads the installed version and keeps it on screen while it
/// refreshes. When the Quark cannot be reached it says so once, in a banner
/// above the tab. The router only opens it for an admin.
class MaintenanceTab extends StatefulWidget {
  /// Creates the tab.
  const MaintenanceTab({
    this.onRefreshingChanged,
    this.featureFlags,
    this.getInstalledVersion,
    this.getBluetoothStatus,
    super.key,
  });

  /// Called with whether a refresh is in flight whenever that changes, so
  /// the page's app bar can show it.
  final ValueChanged<bool>? onRefreshingChanged;

  /// Drives the beta features. Null builds one over the real service; a test
  /// passes one with a fake.
  final FeatureFlagsController? featureFlags;

  /// Reads the installed version. Null calls [FilesService.getInstalledVersion].
  /// A test passes a fake.
  final Future<Map<String, dynamic>> Function()? getInstalledVersion;

  /// Reads whether the Quark can manage a display speaker (#5466). Null
  /// calls [BluetoothService.status]. A test passes a fake.
  final Future<BluetoothStatus> Function()? getBluetoothStatus;

  @override
  State<MaintenanceTab> createState() => _MaintenanceTabState();
}

class _MaintenanceTabState extends State<MaintenanceTab>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final FeatureFlagsController _features =
      widget.featureFlags ?? FeatureFlagsController();

  String? _installedVersion;

  /// Where [_installedVersion]'s release notes live, or null for a dev build.
  String? _installedReleaseUrl;
  String? _versionError;

  /// Whether the Quark reports running in multi-instance mode (#2969).
  bool _multiInstance = false;

  /// Whether the last read failed to reach the Quark at all (#1637).
  bool _disconnected = false;

  /// Whether the Quark has a Bluetooth adapter, which shows the Display
  /// speaker row (#5466). A failed read hides it.
  bool _bluetoothAvailable = false;

  @override
  void initState() {
    super.initState();
    _features.addListener(_onFeaturesChanged);
  }

  void _onFeaturesChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeRefreshing() => widget.onRefreshingChanged?.call(isRefreshing);

  @override
  Future<void> refresh() async {
    if (AppSettings.instance.activeHost == null) {
      setState(() {
        _installedVersion = null;
        _installedReleaseUrl = null;
        _versionError = null;
        _multiInstance = false;
        _disconnected = false;
        _bluetoothAvailable = false;
      });
      return;
    }
    unawaited(_readBluetooth());
    try {
      final installed =
          await (widget.getInstalledVersion ??
              FilesService.getInstalledVersion)();
      if (!mounted) return;
      // A missing field is not a dev build — it is a Quark that answered with
      // something this app cannot read, and saying so beats guessing.
      final semver =
          (installed['semver'] as String?) ?? (installed['version'] as String?);
      setState(() {
        _installedVersion = semver == null
            ? 'Unknown'
            : buildVersionLabel(
                version: semver == 'NOSEMVER' ? '' : semver,
                sha: shortGitSha((installed['gitCommit'] as String?) ?? ''),
              );
        _installedReleaseUrl = releaseNotesUrl(semver ?? '');
        _multiInstance =
            installed['multiInstance'] == true ||
            installed['updatesDisabled'] == true;
        _versionError = null;
        _disconnected = false;
      });
    } catch (e) {
      debugPrint('[maintenance_tab.dart] Error: $e');
      if (!mounted) return;
      setState(() {
        _versionError = Errors.message(e, 'load version info');
        _installedReleaseUrl = null;
        _disconnected = isQuarkUnreachableError(e);
      });
    }
  }

  Future<void> _readBluetooth() async {
    bool available;
    try {
      available =
          (await (widget.getBluetoothStatus ?? BluetoothService.status)())
              .available;
    } catch (_) {
      available = false;
    }
    if (mounted) setState(() => _bluetoothAvailable = available);
  }

  Future<void> _openReleaseNotes(String url) =>
      launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  /// Turns a beta feature on or off for everyone on this Quark (#2542).
  Future<void> _setFeature(String key, bool enabled) async {
    final messenger = ScaffoldMessenger.of(context);
    final error = await _features.setFlag(key, enabled);
    if (error != null && mounted) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  @override
  void dispose() {
    _features.removeListener(_onFeaturesChanged);
    if (widget.featureFlags == null) _features.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The router opens this tab for an admin only, but the role reaches
    // [AppSettings.isAdmin] a moment after a cold start, so it is followed.
    return ValueListenableBuilder<bool>(
      valueListenable: AppSettings.instance.isAdmin,
      builder: (context, isAdmin, _) => SettingsUpdatesTab(
        header: _disconnected
            ? QuarkDisconnectedBanner(onRetry: manualRefresh)
            : null,
        hasHost: AppSettings.instance.activeHost != null,
        isAdmin: isAdmin,
        disconnected: _disconnected,
        installedVersion: _installedVersion,
        installedReleaseUrl: _installedReleaseUrl,
        multiInstance: _multiInstance,
        // A refresh keeps the last version on screen.
        isLoadingVersion: _installedVersion == null && _versionError == null,
        versionError: _versionError,
        onOpenReleaseNotes: _openReleaseNotes,
        onOpenUpdates: () => context.push(AppRoutes.settingsUpdates),
        onOpenDisplaySpeaker: _bluetoothAvailable
            ? () => context.push(AppRoutes.displaySpeaker)
            : null,
        betaFeatures: _features.flags.isEmpty
            ? null
            : BetaFeaturesList(
                flags: _features.flags,
                isSaving: _features.isSaving,
                onChanged: _setFeature,
              ),
      ),
    );
  }
}

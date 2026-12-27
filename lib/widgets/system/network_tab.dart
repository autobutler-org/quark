import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/custom_domain_controller.dart';
import 'package:quark/controllers/remote_access_controller.dart';
import 'package:quark/controllers/remote_access_diagnostics_controller.dart';
import 'package:quark/pages/settings_page.dart'
    show appBuildName, appBuildNumber, buildVersionLabel, gitSha;
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/connected_devices_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/settings/connected_devices_card.dart';
import 'package:quark/widgets/settings/connection_service_card.dart';
import 'package:quark/widgets/settings/connection_service_switch_dialog.dart';
import 'package:quark/widgets/settings/custom_domain_card.dart';
import 'package:quark/widgets/settings/quark_remote_access_diagnostics_card.dart';
import 'package:quark/widgets/settings/remote_access_card.dart';
import 'package:quark/widgets/settings/remote_access_setup_sheet.dart';
import 'package:quark/widgets/settings/settings_network_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings' Network section (#4152), which was Settings' Network tab:
/// the Quark's remote access for the whole household (#2857), the devices
/// connected to it, its name on the network and SSH access, laid out by
/// [SettingsNetworkTab].
///
/// It loads remote access and the connected devices and keeps what it has
/// on screen while it refreshes. When the Quark cannot be reached it says so
/// once, in a banner above the tab. The router only opens it for an admin.
class NetworkTab extends StatefulWidget {
  /// Creates the tab.
  const NetworkTab({
    this.onRefreshingChanged,
    this.connectionService,
    super.key,
  });

  /// The connection service a scanned QR code named (#5660). The tab opens
  /// the dialog that switches to it, filled in, and changes nothing until an
  /// admin confirms.
  final String? connectionService;

  /// Called with whether a refresh is in flight whenever that changes, so
  /// the page's app bar can show it.
  final ValueChanged<bool>? onRefreshingChanged;

  @override
  State<NetworkTab> createState() => _NetworkTabState();
}

class _NetworkTabState extends State<NetworkTab>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final RemoteAccessController _remoteAccess = RemoteAccessController();
  final CustomDomainController _customDomain = CustomDomainController();
  final RemoteAccessDiagnosticsController _diagnostics =
      RemoteAccessDiagnosticsController();

  /// Whether this visit already offered setup for a stored flag that never
  /// enrolled. Once is enough: dismissing the sheet must not reopen it.
  bool _offeredRemoteAccessSetup = false;

  /// The [NetworkTab.connectionService] already offered.
  String? _offeredConnectionService;

  List<ConnectedDevice> _devices = [];
  String? _devicesError;

  /// Whether the last load failed to reach the Quark at all (#1637).
  bool _disconnected = false;

  @override
  void didChangeRefreshing() => widget.onRefreshingChanged?.call(isRefreshing);

  @override
  Future<void> refresh() async {
    if (AppSettings.instance.activeHost == null) {
      _remoteAccess.clear();
      _customDomain.reset();
      setState(() {
        _devices = [];
        _devicesError = null;
        _disconnected = false;
      });
      return;
    }
    await Future.wait([
      _remoteAccess.load(),
      _loadDevices(),
      if (AppSettings.instance.isAdmin.value) _customDomain.load(),
    ]);
    if (!mounted) return;
    final failure = _remoteAccess.loadFailure;
    setState(
      () => _disconnected = failure != null && isQuarkUnreachableError(failure),
    );
    if (!_offerConnectionService()) _offerRemoteAccessSetup();
  }

  @override
  void didUpdateWidget(NetworkTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.connectionService == widget.connectionService) return;
    _offeredConnectionService = null;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _offerConnectionService(),
    );
  }

  /// Opens the switch dialog for a scanned connection service, once, and says
  /// whether it did.
  bool _offerConnectionService() {
    final address = widget.connectionService;
    final status = _remoteAccess.status;
    if (!mounted ||
        address == null ||
        address == _offeredConnectionService ||
        status == null ||
        !status.available ||
        status.mode == null ||
        !AppSettings.instance.isAdmin.value) {
      return false;
    }
    _offeredConnectionService = address;
    unawaited(
      showConnectionServiceDialog(context, _remoteAccess, address: address),
    );
    return true;
  }

  Future<void> _loadDevices() async {
    try {
      final devices = await ConnectedDevicesService.listDevices();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _devicesError = null;
      });
    } catch (e) {
      debugPrint('[network_tab.dart] Error: $e');
      if (!mounted) return;
      setState(() => _devicesError = Errors.message(e, 'load your devices'));
    }
  }

  Future<void> _deleteDevice(int id) async {
    try {
      await ConnectedDevicesService.deleteDevice(id);
      await _loadDevices();
    } catch (e) {
      debugPrint('[network_tab.dart] Error: $e');
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'remove the device'));
    }
  }

  /// Opens the setup sheet when the stored flag is on but enrollment never
  /// finished. The sheet waits for Turn on. This does not enable remote
  /// access (#3611).
  void _offerRemoteAccessSetup() {
    if (_offeredRemoteAccessSetup || !mounted) return;
    final status = _remoteAccess.status;
    if (status == null || !status.available || !status.needsSetup) return;
    if (!AppSettings.instance.isAdmin.value) return;
    _offeredRemoteAccessSetup = true;
    _setUpRemoteAccess();
  }

  /// Opens the remote access setup sheet.
  void _setUpRemoteAccess() =>
      showRemoteAccessSetupSheet(context, _remoteAccess);

  /// Turns remote access on again after it failed to connect.
  Future<void> _retryRemoteAccess() async {
    final messenger = ScaffoldMessenger.of(context);
    final error = await _remoteAccess.enable();
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    } else if (AppSettings.instance.isAdmin.value) {
      unawaited(_customDomain.load());
    }
  }

  /// Confirms, then turns remote access off for the whole household.
  Future<void> _turnOffRemoteAccess() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => RemoteAccessTurnOffDialog(
        onCancel: () => Navigator.of(dialogContext).pop(false),
        onConfirm: () => Navigator.of(dialogContext).pop(true),
      ),
    );
    if (confirmed != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final error = await _remoteAccess.disable();
    if (error == null && AppSettings.instance.isAdmin.value) {
      unawaited(_customDomain.load());
    }
    messenger.showSnackBar(
      SnackBar(content: Text(error ?? 'Remote access is off')),
    );
  }

  @override
  void dispose() {
    _remoteAccess.dispose();
    _customDomain.dispose();
    _diagnostics.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The router opens this tab for an admin only, but the role reaches
    // [AppSettings.isAdmin] a moment after a cold start, so it is followed.
    return ValueListenableBuilder<bool>(
      valueListenable: AppSettings.instance.isAdmin,
      builder: (context, isAdmin, _) => SettingsNetworkTab(
        header: _disconnected
            ? QuarkDisconnectedBanner(onRetry: manualRefresh)
            : null,
        hasHost: AppSettings.instance.activeHost != null,
        isAdmin: isAdmin,
        remoteAccess: ListenableBuilder(
          listenable: _remoteAccess,
          builder: (context, _) {
            final status = _remoteAccess.status;
            final showDiagnostics =
                isAdmin && (status == null || status.available);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RemoteAccessCard(
                  status: status,
                  // A refresh keeps the last answer on screen.
                  isLoading: _remoteAccess.isLoading && status == null,
                  isWorking: _remoteAccess.isWorking,
                  error: _remoteAccess.error,
                  disconnected: _disconnected,
                  isAdmin: isAdmin,
                  onRetry: manualRefresh,
                  onSetUp: _setUpRemoteAccess,
                  onTurnOff: _turnOffRemoteAccess,
                  onTryAgain: _retryRemoteAccess,
                ),
                if (isAdmin) ConnectionServiceCard(controller: _remoteAccess),
                // Admin-only on the Quark, like the endpoints behind them (#1558, #3613).
                if (isAdmin)
                  CustomDomainCard(
                    controller: _customDomain,
                    disconnected: _disconnected,
                  ),
                // Hidden when remote access is unavailable (e.g. multi-instance).
                if (showDiagnostics)
                  QuarkRemoteAccessDiagnosticsCard(
                    controller: _diagnostics,
                    appVersion: buildVersionLabel(
                      version: appBuildName,
                      buildNumber: appBuildNumber,
                      sha: gitSha,
                    ),
                  ),
              ],
            );
          },
        ),
        connectedDevices: ConnectedDevicesCard(
          devices: _devices,
          isLoading: isInitialLoad,
          error: _devicesError,
          disconnected: _disconnected,
          isAdmin: isAdmin,
          onRefresh: manualRefresh,
          onRemove: _deleteDevice,
        ),
      ),
    );
  }
}

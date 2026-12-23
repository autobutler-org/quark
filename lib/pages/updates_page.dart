import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/updates_controller.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Settings > Maintenance > Updates screen (#3113).
///
/// Shows the current and available Quark version, plain-language status (up to
/// date, update ready, installing, waiting, returned to previous version, or
/// paused), an automatic-updates toggle with a local quiet-time picker, manual
/// check and postpone buttons, a confirmed device restart that finishes a
/// downloaded update, and recent update activity.
///
/// A drill-down at `/settings/maintenance/updates`, gated to admins by the router.
/// Pull down to refresh; live admin events also keep the screen current.
class UpdatesPage extends StatefulWidget {
  /// Creates the Updates page over [controller], or the real services when
  /// null.
  const UpdatesPage({this.controller, this.launchExternalUrl, super.key});

  /// Overrides the controller for tests. Created and disposed here when null.
  final UpdatesController? controller;

  /// Overrides external URL launching for tests.
  final Future<bool> Function(Uri uri)? launchExternalUrl;

  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final UpdatesController _controller =
      widget.controller ?? UpdatesController();

  @override
  void initState() {
    _controller.startListening();
    super.initState();
  }

  @override
  Future<void> refresh() => _controller.load();

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _openUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return;
    final launcher = widget.launchExternalUrl;
    if (launcher != null) {
      await launcher(uri);
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _restartDevice() async {
    await _controller.load();
    if (!mounted || !_controller.canRestartDevice) return;
    final confirmed = await confirmAction(
      context,
      title: 'Restart the device?',
      message: _controller.restartDeviceWarning,
      confirmLabel: 'Restart device',
      keyPrefix: 'updates_restart_device',
    );
    if (confirmed != true) return;
    await _controller.restartDevice();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Scaffold(
      key: const ValueKey('updates_page'),
      appBar: const ChromeAppBar(title: Text('Updates')),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: manualRefresh,
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) {
              final hasStatus = _controller.status != null;
              final installedUrl = _controller.installedReleaseUrl;
              final availableUrl = _controller.availableReleaseUrl;
              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.all(tokens.spacingMd),
                children: [
                  if (_controller.isDisconnected) ...[
                    QuarkDisconnectedBanner(onRetry: manualRefresh),
                    SizedBox(height: tokens.spacingMd),
                  ],
                  QuarkSection(
                    title: 'Status',
                    child: QuarkUpdatesStatusCard(
                      state: _controller.visualState,
                      headline: _controller.statusHeadline,
                      message: _controller.statusMessage,
                      rollbackNote: _controller.rollbackNote,
                      installedVersion: _controller.installedVersionLabel,
                      availableVersion: _controller.availableVersionLabel,
                      lastCheckedLabel: _controller.lastCheckedLabel,
                      nextRetryLabel: _controller.nextRetryLabel,
                      isLoading:
                          (isInitialLoad || _controller.isInitialLoading) &&
                          !hasStatus &&
                          _controller.loadError == null,
                      isCheckingNow: _controller.isTriggering,
                      canCheckNow: _controller.canCheckNow,
                      canDefer: _controller.canDeferActive,
                      isDeferring: _controller.isDeferring,
                      canRestartDevice: _controller.canRestartDevice,
                      error:
                          _controller.loadError ??
                          _controller.statusActionError,
                      onCheckNow: _controller.checkNow,
                      onDefer: _controller.deferActiveUpdate,
                      onRestartDevice: _restartDevice,
                      onOpenInstalledReleaseNotes: installedUrl == null
                          ? null
                          : () => _openUrl(installedUrl),
                      onOpenAvailableReleaseNotes: availableUrl == null
                          ? null
                          : () => _openUrl(availableUrl),
                    ),
                  ),
                  if (hasStatus) ...[
                    SizedBox(height: tokens.spacingLg),
                    QuarkSection(
                      title: 'Schedule',
                      child: QuarkAutoUpdateSettingsCard(
                        isAvailable: _controller.isAvailable,
                        enabled: _controller.enabled,
                        quietHour: _controller.quietHour,
                        scheduleSummary: _controller.scheduleSummary,
                        quietHourOptions: _controller.quietHourOptions,
                        unavailableMessage: _controller.unavailableMessage,
                        isSaving:
                            _controller.isSaving ||
                            _controller.isRestartingDevice,
                        error: _controller.settingsError,
                        onEnabledChanged: _controller.setEnabled,
                        onQuietHourChanged: _controller.setQuietHour,
                      ),
                    ),
                    if (_controller.isAvailable) ...[
                      SizedBox(height: tokens.spacingLg),
                      QuarkSection(
                        title: 'Recent activity',
                        child: QuarkUpdateActivityList(
                          items: _controller.activityItems,
                        ),
                      ),
                    ],
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

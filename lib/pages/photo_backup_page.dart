import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/backup_status_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/photo_backup_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Which of the account's phones and computers have photos safely on the
/// Quark (#3569, #3701). A drill-down from Photos at `/photos/backup`, so it
/// has a back button rather than the drawer.
///
/// Shows plain-English per-phone status (`"All 4,212 photos on this phone are
/// safe"` / `"38 not yet"`) via [BackupStatusController] and
/// [BackupStatusList], with pull-to-refresh and a drill-down to
/// `/photos/phone-backup/pending` when items remain. Removing a device asks
/// first, and its photos stay on the Quark.
class PhotoBackupPage extends StatefulWidget {
  /// Creates the page.
  const PhotoBackupPage({
    super.key,
    this.controller,
    this.statusController,
    this.phoneController,
  });

  /// Optional legacy controller override kept for existing tests.
  final PhotoBackupController? controller;

  /// Optional unified status controller override, for tests. Null creates a
  /// [BackupStatusController] wired to [phoneController] or
  /// [PhoneBackupController.instance].
  final BackupStatusController? statusController;

  /// Optional phone backup controller override when creating a default
  /// [BackupStatusController], for tests.
  final PhoneBackupController? phoneController;

  @override
  State<PhotoBackupPage> createState() => _PhotoBackupPageState();
}

class _PhotoBackupPageState extends State<PhotoBackupPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final PhotoBackupController? _legacyController = widget.controller;
  late final BackupStatusController? _statusController =
      widget.controller != null
      ? null
      : (widget.statusController ??
            BackupStatusController.forPhone(
              widget.phoneController ?? PhoneBackupController.instance,
            ));

  @override
  Future<void> refresh() =>
      _legacyController?.load() ?? _statusController!.load();

  Future<void> _forget(String id) async {
    final confirmed = await QuarkWidget.showDialog<bool>(
      context,
      useRootNavigator: true,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Remove this device from the list?',
        body:
            'The photos it copied stay on the Quark. If the device uploads '
            'again it comes back, counting from then.',
        keyPrefix: 'backup_device_forget',
        confirmLabel: 'Remove',
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed != true || !mounted) return;
    if (_legacyController != null) {
      await _legacyController.forget(id);
    } else {
      await _statusController!.forget(id);
    }
  }

  @override
  void dispose() {
    if (widget.statusController == null) _statusController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final legacy = _legacyController;
    if (legacy != null) {
      return ListenableBuilder(
        listenable: legacy,
        builder: (context, _) {
          final error = legacy.error;
          return Scaffold(
            key: const ValueKey('photo_backup_page'),
            appBar: const ChromeAppBar(title: Text('Photo backup')),
            body: SafeArea(
              child: RefreshIndicator(
                onRefresh: manualRefresh,
                child: BackupDeviceList(
                  devices: legacy.devices,
                  isLoading: isInitialLoad,
                  error: error == null
                      ? null
                      : Errors.message(error, legacy.errorAction),
                  onForget: _forget,
                  forgettingId: legacy.forgettingId,
                ),
              ),
            ),
          );
        },
      );
    }

    final statusController = _statusController!;
    return ListenableBuilder(
      listenable: statusController,
      builder: (context, _) {
        final error = statusController.error;
        return Scaffold(
          key: const ValueKey('photo_backup_page'),
          appBar: const ChromeAppBar(title: Text('Photo backup')),
          body: SafeArea(
            child: RefreshIndicator(
              onRefresh: manualRefresh,
              child: BackupStatusList(
                devices: statusController.devices,
                libraries: statusController.libraries,
                notYetItems: statusController.notYetItems,
                notYetTitle: statusController.notYetTitle,
                isLoading: isInitialLoad,
                progressMessage: statusController.progressMessage,
                progressValue: statusController.progressFraction,
                error: error == null
                    ? null
                    : Errors.backupStatus(error, statusController.errorAction),
                indexNotice: statusController.indexNotice,
                onTapPending: (_) => context.push(AppRoutes.phoneBackupPending),
                onSelectLibrary: statusController.selectLibrary,
                onRetryItem: (id) => unawaited(statusController.retryItem(id)),
                onRetryNotYetAll: () =>
                    unawaited(statusController.retryAllNotYet()),
                onBackUpNow: (_) => unawaited(statusController.backUpNow()),
                onRetryAll: (_) => unawaited(statusController.retryFailed()),
                onChangeAccess: (_) =>
                    unawaited(statusController.changeAllowedPhotos()),
                onForget: _forget,
                forgettingId: statusController.forgettingId,
              ),
            ),
          ),
        );
      },
    );
  }
}

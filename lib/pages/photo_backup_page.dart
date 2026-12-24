import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/backup_status_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/photo_backup_controller.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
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
  const PhotoBackupPage({super.key, this.controller, this.statusController});

  /// Optional legacy controller override kept for existing tests.
  final PhotoBackupController? controller;

  /// Optional unified status controller override, for tests. Null creates the
  /// real [BackupStatusController].
  final BackupStatusController? statusController;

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
            BackupStatusController(
              readLocalPhone: _readLivePhoneSnapshot,
              readLocalRecords: _readLivePhoneRecords,
            ));

  static Future<List<BackupStatusPhotoRecord>?> _readLivePhoneRecords() async {
    final phone = PhoneBackupController.instance;
    if (!phone.isSupported) return null;
    final pending = phone.pending;
    if (pending == null || pending.isEmpty) return const [];
    final isShared = phone.settings.toSharedLibrary;
    final libraryId = isShared ? 'shared_library' : 'personal';
    final libraryName = isShared ? 'Shared library' : 'Personal library';
    final libraryKind = isShared
        ? BackupLibraryKind.sharedLibrary
        : BackupLibraryKind.personal;
    final waitingWifi = phone.status.phase == PhoneBackupPhase.waitingForWifi;
    return [
      for (final item in pending)
        BackupStatusPhotoRecord(
          id: item.asset.id,
          libraryId: libraryId,
          libraryName: libraryName,
          libraryKind: libraryKind,
          fileName: item.failure?.name.isNotEmpty == true
              ? item.failure!.name
              : item.asset.id,
          sha256: '',
          modified: item.asset.modified,
          isSafe: false,
          removedOnQuark: item.state == PhoneBackupItemState.removedFromQuark,
          waitingOnICloud: item.state == PhoneBackupItemState.waitingOnICloud,
          waitingForWifi:
              waitingWifi && item.state == PhoneBackupItemState.waiting,
          waitingForDrive: phone.hasUnavailableDrive,
          uploading: item.state == PhoneBackupItemState.uploading,
          failureReason: item.failure?.reason,
        ),
    ];
  }

  static Future<LocalPhoneBackupSnapshot?> _readLivePhoneSnapshot() async {
    final phone = PhoneBackupController.instance;
    if (!phone.isSupported) return null;
    await phone.load();
    await phone.checkLibrary();
    final pending = phone.pending;
    final total = phone.listedCount ?? phone.status.total;
    final pendingCount = pending?.length ?? 0;
    final removedCount = pending == null
        ? 0
        : pending
              .where((p) => p.state == PhoneBackupItemState.removedFromQuark)
              .length;
    final safeCount = total >= pendingCount ? total - pendingCount : 0;
    return LocalPhoneBackupSnapshot(
      label: phone.settings.phoneName,
      backupEnabled: phone.settings.enabled,
      access: backupLibraryAccessFromPhone(phone.photoAccess),
      libraryCount: total,
      safeCount: safeCount,
      pendingCount: pendingCount,
      targetSerial: phone.settings.serial ?? '',
      targetDriveName: phone.deviceName,
      targetDriveOnline: !phone.hasUnavailableDrive,
      isUploading: phone.isRunning,
      failedCount: phone.failures.length,
      waitingICloudCount: phone.status.waitingOnICloud,
      removedOnQuarkCount: removedCount,
      newestSafeAt: phone.newestCapture,
      lastFinishedAt: phone.lastFinishedAt,
      isQuarkUnverified: phone.isQuarkUnverified,
    );
  }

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
                onBackUpNow: (_) =>
                    unawaited(PhoneBackupController.instance.backUpPending()),
                onRetryAll: (_) =>
                    unawaited(PhoneBackupController.instance.retryAll()),
                onChangeAccess: (_) => unawaited(
                  PhoneBackupController.instance.changeAllowedPhotos(),
                ),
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

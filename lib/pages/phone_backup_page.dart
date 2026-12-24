import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/backup_status_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/backup_status_verdict.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/photos/phone_backup_thumbnail.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What this phone has safely on the Quark and what it has not (#4166): the
/// last finished backup, the counts, the newest capture date the Quark
/// holds, what waits on iCloud, and every item that failed with Retry and
/// Retry all. Warns when backup is on but no run has finished in a week.
/// A row counting what is not on the Quark yet opens the list of those
/// photos and videos themselves (#4452).
///
/// A drill-down at `/photos/phone-backup`, opened from the Photos status line and
/// from Settings > Phone backup, so it has a back button rather than the
/// drawer. [PhoneBackupController] reads the phone's library and confirms
/// recorded hashes against the Quark so deletions on the Quark appear here,
/// falling back to the phone's last local record with an offline note when the
/// Quark cannot be reached (#4736).
class PhoneBackupPage extends StatefulWidget {
  /// Creates the page over [controller], [PhoneBackupController.instance]
  /// unless a test passes its own.
  const PhoneBackupPage({super.key, this.controller});

  /// The controller the page reads and drives.
  final PhoneBackupController? controller;

  @override
  State<PhoneBackupPage> createState() => _PhoneBackupPageState();
}

class _PhoneBackupPageState extends State<PhoneBackupPage> {
  late final PhoneBackupController _controller =
      widget.controller ?? PhoneBackupController.instance;

  @override
  void initState() {
    super.initState();
    // The controller is the app's and always live; this only makes sure it
    // has read the ledger before the first run of this launch has.
    // It also reads the library and reconciles recorded hashes with the Quark
    // so counts and the pending row are current (#4736).
    unawaited(_controller.load().then((_) => _controller.checkLibrary()));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final status = _controller.status;
        final running = _controller.isRunning;
        final enabled = _controller.settings.enabled;
        final pending = _controller.pending;
        final total = _controller.listedCount ?? status.total;
        final pendingCount = pending?.length ?? 0;
        final removedCount = pending == null
            ? 0
            : pending
                  .where(
                    (item) =>
                        item.state == PhoneBackupItemState.removedFromQuark,
                  )
                  .length;
        final safeCount = total >= pendingCount ? total - pendingCount : 0;
        final verdict = enabled && _controller.isLoaded && pending != null
            ? photoBackupDeviceVerdict(
                name: _controller.settings.phoneName.isEmpty
                    ? PhoneBackupConfig.fallbackPhoneName
                    : _controller.settings.phoneName,
                isThisDevice: true,
                now: DateTime.now(),
                access: backupLibraryAccessFromPhone(_controller.photoAccess),
                backupEnabled: enabled,
                targetDriveOnline: !_controller.hasUnavailableDrive,
                targetDriveName: _controller.deviceName,
                isUploading: running,
                libraryCount: total,
                safeCount: safeCount,
                pendingCount: pendingCount,
                failedCount: _controller.failures.length,
                waitingICloudCount: status.waitingOnICloud,
                removedOnQuarkCount: removedCount,
                lastFinishedAt: _controller.lastFinishedAt,
                newestSafeAt: _controller.newestCapture,
                isQuarkUnverified: _controller.isQuarkUnverified,
              )
            : null;
        return Scaffold(
          key: const ValueKey('phone_backup_page'),
          appBar: ChromeAppBar(title: const Text(PhoneBackupText.title)),
          body: SafeArea(
            child: RefreshIndicator(
              onRefresh: _controller.checkLibrary,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.all(tokens.spacingMd),
                children: [
                  if (verdict != null) ...[
                    BackupStatusBanner(
                      headline: verdict.headline,
                      tone: verdict.tone,
                      pendingLabel: verdict.pendingLabel,
                      onTapPending: verdict.pendingLabel == null
                          ? null
                          : () => context.push(AppRoutes.phoneBackupPending),
                    ),
                    SizedBox(height: tokens.spacingSm),
                  ],
                  if (!enabled) const QuarkInfoNote(text: PhoneBackupText.off),
                  if (_controller.isQuarkUnverified) ...[
                    if (!enabled) SizedBox(height: tokens.spacingSm),
                    const QuarkInfoNote(
                      key: ValueKey('phone_backup_unverified_note'),
                      text: PhoneBackupText.unverifiedOffline,
                    ),
                  ],
                  PhoneBackupSummary(
                    lastBackup: PhoneBackupText.lastBackup(
                      _controller.lastFinishedAt,
                    ),
                    backedUp: status.backedUp,
                    remaining: status.total - status.backedUp,
                    newestCapture: _controller.newestCapture,
                    waitingOnICloud: status.waitingOnICloud,
                    status: PhoneBackupText.statusLine(status),
                    isRunning: running,
                    warning: _controller.needsCatchUp
                        ? PhoneBackupText.catchUpWarning
                        : null,
                    isLoading: !_controller.isLoaded,
                  ),
                  if (pending != null) ...[
                    SizedBox(height: tokens.spacingMd),
                    SettingsRow(
                      key: const ValueKey('phone_backup_pending_row'),
                      title: Text(PhoneBackupText.pendingCount(pending.length)),
                      chevron: true,
                      onTap: () => context.push(AppRoutes.phoneBackupPending),
                    ),
                  ],
                  SizedBox(height: tokens.spacingLg),
                  PhoneBackupFailureList(
                    failures: [
                      for (final failure in _controller.failures)
                        PhoneBackupFailureItem(
                          id: failure.assetId,
                          name: failure.name.isEmpty
                              ? PhoneBackupText.unnamedItem
                              : failure.name,
                          reason: Errors.phoneBackupFailure(failure.reason),
                        ),
                    ],
                    thumbnailBuilder: (context, item) => PhoneBackupThumbnail(
                      key: ValueKey(item.id),
                      assetId: item.id,
                      controller: _controller,
                    ),
                    onRetry: enabled
                        ? (id) => unawaited(_controller.retry([id]))
                        : null,
                    onRetryAll: enabled
                        ? () => unawaited(_controller.retryAll())
                        : null,
                    isRetrying: running,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

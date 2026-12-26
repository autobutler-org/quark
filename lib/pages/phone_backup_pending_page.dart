import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/photos/phone_backup_thumbnail.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photos and videos on this phone that are not on the Quark yet
/// (#4452, #4736), newest first with the phone's own thumbnails, so a person can
/// see what would be lost if the phone died today. Each says whether it is
/// waiting, uploading, waiting on iCloud, deleted on the Quark, or why it
/// failed; a tap on a failed one retries it, and Back up now runs for them
/// all. With nothing left it says so, with the newest capture date on the
/// Quark.
///
/// A drill-down at `/photos/phone-backup/pending`, opened from the Phone
/// backup screen and the Photos banner, so it has a back button rather than
/// the drawer. Opening or pulling to refresh confirms the phone's recorded
/// hashes against the Quark, falling back to the phone's last local record with
/// an offline note when the Quark cannot be reached.
class PhoneBackupPendingPage extends StatefulWidget {
  /// Creates the page over [controller], [PhoneBackupController.instance]
  /// unless a test passes its own.
  const PhoneBackupPendingPage({super.key, this.controller});

  /// The controller the page reads and drives.
  final PhoneBackupController? controller;

  @override
  State<PhoneBackupPendingPage> createState() => _PhoneBackupPendingPageState();
}

class _PhoneBackupPendingPageState extends State<PhoneBackupPendingPage> {
  late final PhoneBackupController _controller =
      widget.controller ?? PhoneBackupController.instance;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    // Reads the library now rather than waiting for the next run to list it.
    unawaited(_init());
  }

  Future<void> _init() async {
    _loading = true;
    try {
      await _controller.load();
      await _controller.checkLibrary();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final pending = _controller.pending;
        final enabled = _controller.settings.enabled;
        final access = _controller.photoAccess;
        final newest = _controller.newestCapture;
        final error = _controller.libraryError;
        return Scaffold(
          key: const ValueKey('phone_backup_pending_page'),
          appBar: ChromeAppBar(title: const Text(PhoneBackupText.pendingTitle)),
          body: SafeArea(
            child: RefreshIndicator(
              onRefresh: _controller.checkLibrary,
              child: PhoneBackupPendingGrid(
                title: PhoneBackupText.pendingCount(pending?.length ?? 0),
                items: [
                  for (final item in pending ?? const <PhoneBackupPending>[])
                    PhoneBackupPendingItem(
                      id: item.asset.id,
                      isFailed: item.state == PhoneBackupItemState.failed,
                      state: switch (item) {
                        PhoneBackupPending(
                          state: PhoneBackupItemState.failed,
                          failure: final failure?,
                        ) =>
                          Errors.phoneBackupFailure(failure.reason),
                        _ => PhoneBackupText.itemState(item.state),
                      },
                    ),
                ],
                thumbnailBuilder: (context, item) => PhoneBackupThumbnail(
                  key: ValueKey(item.id),
                  assetId: item.id,
                  controller: _controller,
                ),
                emptyMessage: pending == null
                    ? PhoneBackupText.pendingUnknown
                    : PhoneBackupText.nothingPending(
                        newest == null
                            ? null
                            : localizations.formatFullDate(newest),
                        limited: access == PhoneBackupAccess.limited,
                      ),
                note: PhoneBackupText.pendingNote(
                  access: access,
                  enabled: enabled,
                  unverified: _controller.isQuarkUnverified,
                  isLowOnSpace: _controller.status.isLowOnSpace,
                ),
                error: error == null
                    ? null
                    : Errors.message(error, 'read the photos on this phone'),
                onBackUpNow: enabled
                    ? () => unawaited(_controller.backUpPending())
                    : null,
                onRetry: enabled
                    ? (id) => unawaited(_controller.retry([id]))
                    : null,
                isRunning: _controller.isRunning,
                // Until the library is read, unless it never will be.
                isLoading:
                    pending == null &&
                    error == null &&
                    access != PhoneBackupAccess.denied &&
                    _controller.isSupported &&
                    (_loading || _controller.isCheckingLibrary),
              ),
            ),
          ),
        );
      },
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/drive_restore_status_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Storage settings' part in restoring from a backup drive (#5393).
///
/// On a Quark that came back from a backup drive it shows a
/// [DriveRestoreStatusBanner]: how far the copy of the files is, a way to
/// carry on one that stopped, and the result. It reads the state again every
/// few seconds while files are being copied. For an admin it also has the
/// row that shows the Backup Key in a [DriveRestoreKeyReveal], after their
/// password. Draws nothing for anyone else on a Quark that was set up new.
class DriveRestorePanel extends StatefulWidget {
  /// Creates the panel. [controller] replaces the widget's own, for tests.
  const DriveRestorePanel({required this.isAdmin, this.controller, super.key});

  /// Whether the signed-in account is an admin.
  final bool isAdmin;

  /// The controller to use instead of a new one.
  final DriveRestoreStatusController? controller;

  /// How often the copy's progress is read while it runs.
  static const Duration pollInterval = Duration(seconds: 5);

  @override
  State<DriveRestorePanel> createState() => _DriveRestorePanelState();
}

class _DriveRestorePanelState extends State<DriveRestorePanel> {
  late final DriveRestoreStatusController _controller =
      widget.controller ?? DriveRestoreStatusController();
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _controller.load();
    _poll = Timer.periodic(DriveRestorePanel.pollInterval, (_) {
      if (_controller.copying) _controller.load();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _showKey() async {
    await QuarkWidget.showDialog<void>(
      context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final error = _controller.keyError;
          return DriveRestoreKeyReveal(
            words: _controller.keyWords,
            isWorking: _controller.revealing,
            error: error == null ? null : Errors.backupKey(error),
            onSubmit: _controller.revealKey,
            onClose: () => Navigator.of(dialogContext).pop(),
          );
        },
      ),
    );
    _controller.forgetKey();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final restore = _controller.restore;
        final error = _controller.error;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (restore != null) ...[
              DriveRestoreStatusBanner(
                phase: switch (restore.phase) {
                  DriveRestorePhase.copying => DriveRestoreBannerPhase.copying,
                  DriveRestorePhase.interrupted =>
                    DriveRestoreBannerPhase.interrupted,
                  DriveRestorePhase.done => DriveRestoreBannerPhase.done,
                },
                driveName: restore.driveName,
                progress: restore.progress,
                filesRestored: restore.filesRestored,
                leftOut: restore.leftOut,
                error: error == null
                    ? null
                    : restore.phase == DriveRestorePhase.interrupted
                    ? Errors.retryJob(error)
                    : Errors.message(error, 'dismiss the restore'),
                onRetry: widget.isAdmin ? _controller.retry : null,
                onDismiss: widget.isAdmin ? _controller.dismiss : null,
              ),
              const SizedBox(height: 16),
            ],
            if (widget.isAdmin) ...[
              Card(
                margin: EdgeInsets.zero,
                child: ListTile(
                  key: const ValueKey('drive_restore_backup_key_tile'),
                  leading: const Icon(QuarkIcons.key),
                  title: const Text('Backup Key'),
                  subtitle: const Text(
                    'The 16 words that open your backup drives on a new '
                    'Quark if this one is lost.',
                  ),
                  trailing: const Icon(QuarkIcons.chevron_right),
                  onTap: _showKey,
                ),
              ),
              const SizedBox(height: 16),
            ],
          ],
        );
      },
    );
  }
}

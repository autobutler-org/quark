import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/drive_restore_status_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Storage settings' part in restoring from a backup drive (#5393, #6086).
///
/// On a Quark that came back from a backup drive it shows a
/// [DriveRestoreStatusBanner]: how far the copy of the files is, a way to
/// carry on one that stopped, and—once the copy finishes—the post-restore
/// checklist (which can be dismissed and reopened until every step is done).
/// It reads the state again every few seconds while files are being copied.
/// For an admin it also has the row that shows the Backup Key in a
/// [DriveRestoreKeyReveal], after their password. Draws nothing for anyone
/// else on a Quark that was set up new.
class DriveRestorePanel extends StatefulWidget {
  /// Creates the panel. [controller] replaces the widget's own, for tests.
  const DriveRestorePanel({
    required this.isAdmin,
    this.controller,
    this.backupKeyConfirmed,
    this.onBackupKeyConfirmed,
    this.onOpenBackups,
    this.onOpenPeople,
    this.onOpenNetwork,
    super.key,
  });

  /// Whether the signed-in account is an admin.
  final bool isAdmin;

  /// The controller to use instead of a new one.
  final DriveRestoreStatusController? controller;

  /// Whether the Backup Key has already been confirmed written down. When
  /// false, tapping the Backup Key row runs the sampled-word confirmation
  /// check before finishing.
  final bool? backupKeyConfirmed;

  /// Called after the admin confirms writing down the Backup Key.
  final VoidCallback? onBackupKeyConfirmed;

  /// Called when the admin opens the "Turn backups back on" checklist step.
  final VoidCallback? onOpenBackups;

  /// Called when the admin opens the "Everyone signs in again" checklist step.
  final VoidCallback? onOpenPeople;

  /// Called when the admin opens the "Turn remote access back on" checklist
  /// step.
  final VoidCallback? onOpenNetwork;

  /// How often the copy's progress is read while it runs.
  static const Duration pollInterval = Duration(seconds: 5);

  /// Opens the Backup Key reveal dialog backed by [controller], optionally
  /// requiring the sampled-word check before recording confirmation (#6086).
  static Future<void> showBackupKeyDialog(
    BuildContext context,
    DriveRestoreStatusController controller, {
    required bool requireConfirmation,
    VoidCallback? onConfirmed,
  }) async {
    await QuarkWidget.showDialog<void>(
      context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final error = controller.keyError;
          return DriveRestoreKeyReveal(
            words: controller.keyWords,
            isWorking: controller.revealing,
            error: error == null ? null : Errors.backupKey(error),
            requireConfirmation: requireConfirmation,
            confirming: controller.confirmingKey,
            checkIndexes: controller.checkIndexes,
            checkError: controller.checkError,
            isSavingConfirmation: controller.savingConfirmation,
            onSubmit: controller.revealKey,
            onContinueToCheck: controller.startConfirmingKey,
            onBackToWords: controller.backToWords,
            onConfirmWords: (typed) async {
              final ok = await controller.confirmKeyWords(typed);
              if (ok && dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
                onConfirmed?.call();
              }
            },
            onClose: () => Navigator.of(dialogContext).pop(),
          );
        },
      ),
    );
    controller.forgetKey();
  }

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

  Future<void> _showKey({bool? requireConfirmation}) =>
      DriveRestorePanel.showBackupKeyDialog(
        context,
        _controller,
        requireConfirmation:
            requireConfirmation ?? (widget.backupKeyConfirmed == false),
        onConfirmed: widget.onBackupKeyConfirmed,
      );

  Future<void> _toggleStep(DriveRestoreChecklistStep step) async {
    final wasDone = _controller.completedSteps.contains(step);
    await _controller.toggleStep(step);
    if (!wasDone &&
        step == DriveRestoreChecklistStep.backupKey &&
        _controller.completedSteps.contains(step)) {
      widget.onBackupKeyConfirmed?.call();
    }
  }

  void _openStep(DriveRestoreChecklistStep step) {
    switch (step) {
      case DriveRestoreChecklistStep.backups:
        widget.onOpenBackups?.call();
      case DriveRestoreChecklistStep.signIn:
        widget.onOpenPeople?.call();
      case DriveRestoreChecklistStep.remoteAccess:
        widget.onOpenNetwork?.call();
      case DriveRestoreChecklistStep.backupKey:
        unawaited(_showKey(requireConfirmation: true));
    }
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
                completedSteps: _controller.completedSteps,
                error: error == null
                    ? null
                    : restore.phase == DriveRestorePhase.interrupted
                    ? Errors.retryJob(error)
                    : Errors.message(error, 'update the restore checklist'),
                onRetry: widget.isAdmin ? _controller.retry : null,
                onDismiss: widget.isAdmin ? _controller.dismiss : null,
                onToggleStep: widget.isAdmin ? _toggleStep : null,
                onOpenStep: widget.isAdmin ? _openStep : null,
              ),
              const SizedBox(height: 16),
            ] else if (widget.isAdmin && _controller.checklistDismissed) ...[
              Card(
                margin: EdgeInsets.zero,
                child: ListTile(
                  key: const ValueKey('drive_restore_checklist_reopen'),
                  leading: const Icon(QuarkIcons.restore),
                  title: const Text('After-restore checklist'),
                  subtitle: Text(
                    '${_controller.remainingChecklistCount} of '
                    '${DriveRestoreChecklistStep.values.length} steps left',
                  ),
                  trailing: const Icon(QuarkIcons.chevron_right),
                  onTap: _controller.reopen,
                ),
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

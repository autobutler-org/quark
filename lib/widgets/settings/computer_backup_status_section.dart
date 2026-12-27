import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/computer_backup_status_controller.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_verdict.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The account's other computers in Settings, each with how its folder backup
/// is doing and when it last said so (#5579): a package [BackupStatusCard] per
/// computer over [ComputerBackupStatusController]. Shows nothing for an
/// account that has none.
///
/// App-coupled: it reads and drives the controller, asks before a computer is
/// taken off the list, and words a failure with [Errors].
///
/// Keys: those of [BackupStatusCard] with the computer's id,
/// `computer_backup_status_error` on a failure, and
/// `computer_backup_forget_confirm` and `computer_backup_forget_cancel` on the
/// question before a computer is removed.
///
/// ```dart
/// ComputerBackupStatusSection(controller: controller, isOnComputer: false)
/// ```
class ComputerBackupStatusSection extends StatelessWidget {
  /// Creates the section over [controller].
  const ComputerBackupStatusSection({
    required this.controller,
    required this.isOnComputer,
    this.now = DateTime.now,
    super.key,
  });

  /// The controller the section reads and drives. Whoever owns it loads it.
  final ComputerBackupStatusController controller;

  /// Whether this device backs up folders too, so that the list is about the
  /// other ones.
  final bool isOnComputer;

  /// The time, for how long ago a computer reported.
  final DateTime Function() now;

  Future<void> _forget(BuildContext context, ComputerBackup computer) async {
    final confirmed = await QuarkWidget.showDialog<bool>(
      context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: ComputerBackupText.forgetTitle(computer.report.name),
        body: ComputerBackupText.forgetBody,
        keyPrefix: 'computer_backup_forget',
        confirmLabel: 'Remove',
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed == true) await controller.forget(computer.id);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final tokens = QuarkTokens.of(context);
      final error = controller.error;
      if (controller.isEmpty) return const SizedBox.shrink();
      final now = this.now();
      return QuarkSection(
        title: isOnComputer
            ? ComputerBackupText.otherComputersTitle
            : ComputerBackupText.computersTitle,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacingMd,
          children: [
            if (error != null)
              Text(
                Errors.message(error, controller.errorAction),
                key: const ValueKey('computer_backup_status_error'),
                style: TextStyle(color: tokens.error),
              ),
            for (final computer in controller.computers)
              BackupStatusCard(
                device: computerBackupVerdict(
                  report: computer.report,
                  state: computer.state,
                  reportedAt: computer.reportedAt,
                  now: now,
                ).asDevice(id: computer.id, name: computer.report.name),
                onForget: () => _forget(context, computer),
                isForgetting: controller.forgettingId == computer.id,
                forgetTooltip: ComputerBackupText.forgetTooltip,
              ),
          ],
        ),
      );
    },
  );
}

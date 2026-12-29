import 'package:flutter/widgets.dart';
import 'package:quark/controllers/restart_controller.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';

/// Asks the admin to confirm a restart, saying what it will take down (#5930).
/// Both places that offer **Restart** ask through this, then restart through
/// [controller]. True only when the admin confirmed.
///
/// Reloads [controller] first, so the warning about running uploads and the
/// waiting update is current. Its buttons are keyed `restart_cancel` and
/// `restart_confirm`.
Future<bool> confirmRestart(
  BuildContext context,
  RestartController controller,
) async {
  await controller.load();
  if (!context.mounted || !controller.isAvailable) return false;
  final confirmed = await confirmAction(
    context,
    title: 'Restart?',
    message: controller.confirmation,
    confirmLabel: 'Restart',
    keyPrefix: 'restart',
  );
  return confirmed ?? false;
}

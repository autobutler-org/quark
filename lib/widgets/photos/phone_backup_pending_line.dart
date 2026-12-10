import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The small "not on the Quark yet" banner above the Photos grid on a phone
/// (#4452), while backup is on and some of the phone's photos and videos are
/// not on the Quark. A tap opens the list of them.
///
/// App-coupled: it reads [PhoneBackupController] and pushes
/// [AppRoutes.phoneBackupPending]. It takes no room otherwise, and puts no
/// badge on any photo.
///
/// Key: `phone_backup_pending_banner` on the banner.
class PhoneBackupPendingLine extends StatelessWidget {
  /// Creates the banner over [controller], [PhoneBackupController.instance]
  /// unless a test passes its own.
  const PhoneBackupPendingLine({super.key, this.controller, this.onTap});

  /// The controller the banner reads.
  final PhoneBackupController? controller;

  /// Called on a tap. Null opens the list of what is not on the Quark yet.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final controller = this.controller ?? PhoneBackupController.instance;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final count = controller.settings.enabled
            ? controller.pending?.length ?? 0
            : 0;
        if (count == 0) return const SizedBox.shrink();
        return PhoneBackupPendingBanner(
          message: PhoneBackupText.pendingCount(count),
          onTap: onTap ?? () => context.push(AppRoutes.phoneBackupPending),
        );
      },
    );
  }
}

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One line at the top of Photos saying where phone backup stands (#4162):
/// "Backing up 120 of 3,400" during a run, then "Backed up just now" or
/// "3 couldn't be backed up".
///
/// App-coupled: it reads [PhoneBackupController], and a tap opens the Phone
/// backup screen (#4166). It takes no room while backup is off or has not
/// run.
///
/// Key: `phone_backup_status_line` on the line.
class PhoneBackupStatusLine extends StatelessWidget {
  /// Creates the line over [controller], [PhoneBackupController.instance]
  /// unless a test passes its own.
  const PhoneBackupStatusLine({super.key, this.controller, this.onTap});

  /// The controller the line reads.
  final PhoneBackupController? controller;

  /// Called on a tap. Null opens the Phone backup screen.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final controller = this.controller ?? PhoneBackupController.instance;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final status = controller.status;
        final text = controller.settings.enabled
            ? PhoneBackupText.statusLine(status)
            : null;
        if (text == null) return const SizedBox.shrink();
        final tokens = QuarkTokens.of(context);
        return Semantics(
          button: true,
          child: QuarkTappable(
            key: const ValueKey('phone_backup_status_line'),
            onTap: onTap ?? () => context.push(AppRoutes.phoneBackup),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingMd,
                vertical: tokens.spacingXs,
              ),
              child: Row(
                children: [
                  if (status.phase == PhoneBackupPhase.running) ...[
                    const QuarkLoader(size: 14),
                    SizedBox(width: tokens.spacingSm),
                  ],
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color:
                            status.failed > 0 &&
                                status.phase == PhoneBackupPhase.finished
                            ? tokens.error
                            : tokens.mutedForeground,
                      ),
                    ),
                  ),
                  Icon(
                    QuarkIcons.chevron_right,
                    size: 16,
                    color: tokens.mutedForeground,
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

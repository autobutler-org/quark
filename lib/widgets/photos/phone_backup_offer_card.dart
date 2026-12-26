import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark/widgets/settings/ask_for_mobile_data_backup.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The card at the top of Photos that turns phone backup on (#5571). It takes
/// no room once backup is on, or after its dismiss button, which puts it away
/// for good for this account on this phone.
///
/// App-coupled: it reads and drives [PhoneBackupOfferController], which decides
/// who sees it, and opens the backup's own questions.
///
/// Keys: `phone_backup_offer_card` on the card, `phone_backup_offer_enable`
/// on the button, and [WelcomeCard]'s `welcome_card_dismiss`.
class PhoneBackupOfferCard extends StatelessWidget {
  /// Creates the card over [controller],
  /// [PhoneBackupOfferController.instance] unless a test passes its own.
  const PhoneBackupOfferCard({super.key, this.controller});

  /// The controller the card reads and drives.
  final PhoneBackupOfferController? controller;

  @override
  Widget build(BuildContext context) {
    final controller = this.controller ?? PhoneBackupOfferController.instance;
    return ListenableBuilder(
      listenable: controller,
      builder: (_, _) {
        if (!controller.showsCard) return const SizedBox.shrink();
        final tokens = QuarkTokens.of(context);
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingMd,
            vertical: tokens.spacingSm,
          ),
          child: WelcomeCard(
            key: const ValueKey('phone_backup_offer_card'),
            headline: PhoneBackupText.offerTitle,
            message: controller.error == null
                ? PhoneBackupText.offerDetail
                : Errors.message(controller.error, 'turn on photo backup'),
            actions: [
              if (controller.isTurningOn)
                const QuarkLoader(size: 20)
              else
                QuarkBarChip(
                  key: const ValueKey('phone_backup_offer_enable'),
                  icon: QuarkIcons.cloud_sync_outlined,
                  label: PhoneBackupText.offerTurnOn,
                  keepLabel: true,
                  onPressed: () => unawaited(
                    controller.turnOn(
                      pick: (targets, initial, notice) =>
                          showDeviceUploadPicker(
                            context,
                            targets,
                            initial: initial,
                            notice: notice,
                          ),
                      askMobileData: () => askForMobileDataBackup(context),
                    ),
                  ),
                ),
            ],
            onDismiss: () => unawaited(controller.dismissCard()),
          ),
        );
      },
    );
  }
}

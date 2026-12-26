import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/phone_backup_config.dart';

/// Asks whether phone backup may also use mobile data (#5565), the first
/// time backup is turned on in Settings or from an invitation.
///
/// True only for **Use mobile data**. **Wi-Fi only** and closing the
/// question are both false, so mobile data is never spent without a yes.
/// Null when [context] is gone and nothing was asked.
///
/// Keys: `phone_backup_mobile_data_confirm` and
/// `phone_backup_mobile_data_cancel`.
Future<bool?> askForMobileDataBackup(BuildContext context) async {
  if (!context.mounted) return null;
  return await confirmAction(
        context,
        title: PhoneBackupText.mobileDataTitle,
        message: PhoneBackupText.mobileDataDetail,
        confirmLabel: PhoneBackupText.mobileDataAllow,
        cancelLabel: PhoneBackupText.wifiOnly,
        keyPrefix: 'phone_backup_mobile_data',
      ) ??
      false;
}

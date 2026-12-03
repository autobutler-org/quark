import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/backup_device_item.dart';
import '../theme/quark_tokens.dart';
import 'backup_device_list/backup_device_card.dart';

/// The devices an account copies photos from, and for each one whether its
/// photos are safely on the Quark (#3569).
///
/// Each card leads with one sentence chosen by the device's
/// [BackupDeviceStatus]: a warning when the device has photos newer than its
/// last copy or has not copied in a long while, a plain "can't check" when
/// the device cannot say what its library holds, and a confirmation only for
/// what was actually compared. Under it are the facts: when photos were last
/// copied, how many are on the Quark, the newest one's date, and what the
/// device said its own library holds.
///
/// The caller decides each status and holds the data. [isLoading] shows a
/// loader while there are no [devices] yet, [error] a message the caller
/// wrote above the list, and an empty list says how a device gets on it.
/// [onForget] removes a device, such as a phone that was replaced; null hides
/// Remove. [forgettingId] disables it on the device being removed.
///
/// Key prefixes: `backup_device_list` on the list, `backup_device_list_empty`
/// on the empty state, `backup_device_list_error` on the error,
/// `backup_device_<id>` on each card, `backup_device_status_<id>` on its
/// sentence, and `backup_device_forget_<id>` on its Remove.
///
/// ```dart
/// BackupDeviceList(
///   devices: controller.devices,
///   isLoading: controller.isLoading,
///   error: error == null ? null : Errors.message(error, 'check your backup'),
///   onForget: controller.forget,
/// );
/// ```
class BackupDeviceList extends StatelessWidget {
  /// Creates the list.
  const BackupDeviceList({
    required this.devices,
    this.isLoading = false,
    this.error,
    this.onForget,
    this.forgettingId,
    super.key,
  });

  /// The devices, in the order shown.
  final List<BackupDeviceItem> devices;

  /// Whether the devices are loading. Shown only while [devices] is empty.
  final bool isLoading;

  /// A user-facing message for a failed load or removal, or null.
  final String? error;

  /// Called with a device's id by its Remove. Null hides Remove.
  final ValueChanged<String>? onForget;

  /// The id of the device being removed, or null.
  final String? forgettingId;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onForget = this.onForget;
    if (isLoading && devices.isEmpty && error == null) {
      return const Center(child: QuarkLoader());
    }
    return ListView(
      key: const ValueKey('backup_device_list'),
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (error != null)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingMd),
            child: Row(
              key: const ValueKey('backup_device_list_error'),
              spacing: tokens.spacingSm,
              children: [
                Icon(QuarkIcons.error_outline, size: 18, color: tokens.warning),
                Expanded(
                  child: Text(
                    error,
                    style: TextStyle(color: tokens.foreground),
                  ),
                ),
              ],
            ),
          ),
        if (devices.isEmpty && error == null)
          Padding(
            key: const ValueKey('backup_device_list_empty'),
            padding: EdgeInsets.symmetric(vertical: tokens.spacingLg),
            child: Column(
              spacing: tokens.spacingSm,
              children: [
                Icon(
                  QuarkIcons.smartphone,
                  size: 40,
                  color: tokens.mutedForeground,
                ),
                Text(
                  'No device has copied photos yet',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: tokens.foreground,
                  ),
                ),
                Text(
                  'Upload photos from a phone or computer, and it shows up '
                  'here with what is safely on the Quark.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: tokens.mutedForeground),
                ),
              ],
            ),
          ),
        for (final device in devices)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingMd),
            child: BackupDeviceCard(
              device: device,
              isForgetting: forgettingId == device.id,
              onForget: onForget == null ? null : () => onForget(device.id),
            ),
          ),
      ],
    );
  }
}

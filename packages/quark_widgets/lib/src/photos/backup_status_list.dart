import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_info_note.dart';
import '../core/quark_loader.dart';
import '../models/backup_status_device_item.dart';
import '../theme/quark_tokens.dart';
import 'backup_status_card.dart';

/// Scrollable list of per-phone and per-computer photo backup status cards
/// (#3701), with optional library-level notices (such as an unfinished hash
/// index pass), explicit loading/error/empty states, and caller-provided
/// callbacks.
///
/// Key prefixes: `backup_status_list` on the list, `backup_status_list_empty`
/// on the empty state, `backup_status_list_error` on the error row,
/// `backup_status_list_index_note` on the indexing notice, and every key of
/// `BackupStatusCard` (`backup_status_card_<id>`, `backup_status_headline_<id>`,
/// `backup_status_pending_<id>`, `backup_status_back_up_<id>`,
/// `backup_status_retry_<id>`, `backup_status_access_<id>`,
/// `backup_status_forget_<id>`).
///
/// ```dart
/// BackupStatusList(
///   devices: controller.devices,
///   isLoading: controller.isLoading,
///   error: error == null ? null : Errors.backupStatus(error, 'check backup'),
///   onTapPending: (id) => openPending(),
///   onForget: confirmForget,
/// );
/// ```
class BackupStatusList extends StatelessWidget {
  /// Creates a backup status list.
  const BackupStatusList({
    required this.devices,
    this.isLoading = false,
    this.error,
    this.indexNotice,
    this.onTapPending,
    this.onBackUpNow,
    this.onRetryAll,
    this.onChangeAccess,
    this.onForget,
    this.forgettingId,
    super.key,
  });

  /// Per-device status items, this device first.
  final List<BackupStatusDeviceItem> devices;

  /// Whether the list is loading. Shows a loader while [devices] is empty.
  final bool isLoading;

  /// User-facing error sentence composed by the app, or null.
  final String? error;

  /// Optional library-level notice (for example when the Quark is still
  /// finishing its library hash index).
  final String? indexNotice;

  /// Called with a device's id when its compact pending chip is tapped.
  final ValueChanged<String>? onTapPending;

  /// Called with a device's id when **Back up now** is tapped.
  final ValueChanged<String>? onBackUpNow;

  /// Called with a device's id when **Retry all** is tapped.
  final ValueChanged<String>? onRetryAll;

  /// Called with a device's id when **Change which photos** is tapped.
  final ValueChanged<String>? onChangeAccess;

  /// Called with a device's id when **Remove from this list** is tapped.
  final ValueChanged<String>? onForget;

  /// Device id currently being removed, disabling its Remove button.
  final String? forgettingId;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final indexNotice = this.indexNotice;
    if (isLoading && devices.isEmpty && error == null) {
      return const Center(child: QuarkLoader());
    }
    return ListView(
      key: const ValueKey('backup_status_list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (error != null)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingMd),
            child: Row(
              key: const ValueKey('backup_status_list_error'),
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
        if (indexNotice != null)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingMd),
            child: QuarkInfoNote(
              key: const ValueKey('backup_status_list_index_note'),
              text: indexNotice,
            ),
          ),
        if (devices.isEmpty && error == null)
          Padding(
            key: const ValueKey('backup_status_list_empty'),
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
                  'No phone has backed up photos yet',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: tokens.foreground,
                  ),
                ),
                Text(
                  'Turn on Phone backup on a phone, or upload photos from '
                  'this device, to see what is safe on your Quark.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: tokens.mutedForeground),
                ),
              ],
            ),
          ),
        for (final device in devices)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingMd),
            child: BackupStatusCard(
              device: device,
              isForgetting: forgettingId == device.id,
              onTapPending: onTapPending == null
                  ? null
                  : () => onTapPending!(device.id),
              onBackUpNow: onBackUpNow == null
                  ? null
                  : () => onBackUpNow!(device.id),
              onRetryAll: onRetryAll == null
                  ? null
                  : () => onRetryAll!(device.id),
              onChangeAccess: onChangeAccess == null
                  ? null
                  : () => onChangeAccess!(device.id),
              onForget: onForget == null ? null : () => onForget!(device.id),
            ),
          ),
      ],
    );
  }
}

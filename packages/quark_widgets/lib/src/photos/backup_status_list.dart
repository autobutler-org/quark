import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_info_note.dart';
import '../core/quark_loader.dart';
import '../models/backup_status_device_item.dart';
import '../models/backup_status_library_item.dart';
import '../models/backup_status_not_yet_item.dart';
import '../theme/quark_tokens.dart';
import 'backup_status_card.dart';
import 'backup_status_library_card.dart';
import 'backup_status_not_yet_list.dart';

/// Scrollable view of per-phone, per-library, and not-yet photo backup status
/// (#3701), with optional library-level notices, a plain-English checking
/// progress bar for large libraries instead of a bare spinner, explicit
/// loading/error/empty states, and caller-provided callbacks.
///
/// Key prefixes: `backup_status_list` on the list, `backup_status_list_empty`
/// on the empty state, `backup_status_list_error` on the error row,
/// `backup_status_list_progress` on the checking progress card,
/// `backup_status_list_index_note` on the indexing notice,
/// `backup_status_libraries_section` on the libraries heading, every key of
/// `BackupStatusLibraryCard` (`backup_status_library_card_<id>`,
/// `backup_status_library_headline_<id>`,
/// `backup_status_library_pending_<id>`), every key of `BackupStatusNotYetList`
/// (`backup_status_not_yet_list`, `backup_status_not_yet_empty`,
/// `backup_status_not_yet_retry_all`, `backup_status_not_yet_item_<id>`,
/// `backup_status_not_yet_reason_<id>`, `backup_status_not_yet_retry_<id>`),
/// and every key of `BackupStatusCard` (`backup_status_card_<id>`,
/// `backup_status_headline_<id>`, `backup_status_pending_<id>`,
/// `backup_status_back_up_<id>`, `backup_status_retry_<id>`,
/// `backup_status_access_<id>`, `backup_status_forget_<id>`).
///
/// ```dart
/// BackupStatusList(
///   devices: controller.devices,
///   libraries: controller.libraries,
///   notYetItems: controller.notYetItems,
///   progressMessage: controller.progressMessage,
///   progressValue: controller.progressFraction,
///   isLoading: controller.isLoading,
///   error: error == null ? null : Errors.backupStatus(error, 'check backup'),
///   onTapPending: (id) => openPending(),
///   onSelectLibrary: controller.selectLibrary,
///   onRetryItem: controller.retryItem,
///   onRetryNotYetAll: controller.retryAllNotYet,
///   onForget: confirmForget,
/// );
/// ```
class BackupStatusList extends StatelessWidget {
  /// Creates a backup status list.
  const BackupStatusList({
    required this.devices,
    this.libraries = const [],
    this.notYetItems = const [],
    this.notYetTitle = 'Not yet on your Quark',
    this.isLoading = false,
    this.progressMessage,
    this.progressValue,
    this.error,
    this.indexNotice,
    this.onTapPending,
    this.onBackUpNow,
    this.onRetryAll,
    this.onChangeAccess,
    this.onForget,
    this.onSelectLibrary,
    this.onRetryItem,
    this.onRetryNotYetAll,
    this.forgettingId,
    super.key,
  });

  /// Per-device status items, this device first.
  final List<BackupStatusDeviceItem> devices;

  /// Per-library and shared-album status items for this account or phone.
  final List<BackupStatusLibraryItem> libraries;

  /// Items not yet safely on the Quark, each carrying a plain-English reason.
  final List<BackupStatusNotYetItem> notYetItems;

  /// Heading shown above [notYetItems].
  final String notYetTitle;

  /// Whether the list is loading. Shows a loader while [devices] and
  /// [libraries] are empty and [progressMessage] is null.
  final bool isLoading;

  /// Plain-English progress message while checking a large library (for
  /// example `"Checking 12,000 of 100,000 photos…"`), rendered in place of an
  /// indeterminate spinner.
  final String? progressMessage;

  /// Determinate progress fraction from `0.0` to `1.0` accompanying
  /// [progressMessage], or null when indeterminate.
  final double? progressValue;

  /// User-facing error sentence composed by the app, or null.
  final String? error;

  /// Optional library-level notice (for example when the Quark is still
  /// finishing its library hash index).
  final String? indexNotice;

  /// Called with a device's id when its compact pending chip is tapped.
  final ValueChanged<String>? onTapPending;

  /// Called with a device's id when **Back up now** is tapped.
  final ValueChanged<String>? onBackUpNow;

  /// Called with a device's id when **Retry all** on a device card is tapped.
  final ValueChanged<String>? onRetryAll;

  /// Called with a device's id when **Change which photos** is tapped.
  final ValueChanged<String>? onChangeAccess;

  /// Called with a device's id when **Remove from this list** is tapped.
  final ValueChanged<String>? onForget;

  /// Called with a library's id when its card is tapped to filter [notYetItems].
  final ValueChanged<String>? onSelectLibrary;

  /// Called with an item's id when **Retry** is tapped in [notYetItems].
  final ValueChanged<String>? onRetryItem;

  /// Called when **Retry all** is tapped in [notYetItems].
  final VoidCallback? onRetryNotYetAll;

  /// Device id currently being removed, disabling its Remove button.
  final String? forgettingId;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final indexNotice = this.indexNotice;
    final progressMessage = this.progressMessage;
    if (isLoading &&
        devices.isEmpty &&
        libraries.isEmpty &&
        error == null &&
        progressMessage == null) {
      return const Center(child: QuarkLoader());
    }
    return ListView(
      key: const ValueKey('backup_status_list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (progressMessage != null)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingMd),
            child: Container(
              key: const ValueKey('backup_status_list_progress'),
              padding: EdgeInsets.all(tokens.spacingMd),
              decoration: BoxDecoration(
                color: tokens.card,
                borderRadius: BorderRadius.circular(tokens.radiusLg),
                border: Border.all(
                  color: tokens.primary.withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: tokens.spacingSm,
                children: [
                  Text(
                    progressMessage,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: tokens.foreground,
                    ),
                  ),
                  if (progressValue != null)
                    LinearProgressIndicator(
                      value: progressValue!.clamp(0.0, 1.0),
                      color: tokens.primary,
                      backgroundColor: tokens.background,
                    ),
                ],
              ),
            ),
          ),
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
        if (libraries.isNotEmpty) ...[
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingSm),
            child: Text(
              'Libraries',
              key: const ValueKey('backup_status_libraries_section'),
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: tokens.mutedForeground,
              ),
            ),
          ),
          for (final library in libraries)
            Padding(
              padding: EdgeInsets.only(bottom: tokens.spacingSm),
              child: BackupStatusLibraryCard(
                library: library,
                onTap: onSelectLibrary == null
                    ? null
                    : () => onSelectLibrary!(library.id),
              ),
            ),
          SizedBox(height: tokens.spacingSm),
        ],
        if (notYetItems.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingMd),
            child: BackupStatusNotYetList(
              title: notYetTitle,
              items: notYetItems,
              onRetryItem: onRetryItem,
              onRetryAll: onRetryNotYetAll,
            ),
          ),
        if (devices.isEmpty &&
            libraries.isEmpty &&
            notYetItems.isEmpty &&
            error == null &&
            progressMessage == null)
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

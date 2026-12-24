// cspell:ignore opds OPDS KOReader Kobo
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/opds_setup_models.dart';
import '../theme/quark_tokens.dart';

/// Settings card for managing reading app and e-reader OPDS device passwords
/// (#4921).
///
/// Renders loading, error, empty, and active-device states strictly from
/// passed-in data, calling back out when the user adds a reading app, opens
/// setup instructions, retries loading, or removes a device.
///
/// Key prefixes: `opds_setup_card`, `opds_setup_device_<id>`,
/// `opds_setup_remove_<id>`, `opds_setup_add`, `opds_setup_show_guides`, and
/// `opds_setup_retry`.
///
/// ```dart
/// OpdsSetupSectionCard(
///   devices: [
///     OpdsDeviceItem(
///       id: '1',
///       label: 'Kindle Paperwhite',
///       prefix: 'K7M9',
///       createdLabel: '2 days ago',
///       lastUsedLabel: 'Last used 5m ago',
///     ),
///   ],
///   onAddDevice: () => openCreateDialog(),
///   onRemoveDevice: (id) => confirmRemove(id),
/// );
/// ```
class OpdsSetupSectionCard extends StatelessWidget {
  /// Creates the Reading apps & e-readers settings card.
  const OpdsSetupSectionCard({
    required this.devices,
    required this.onAddDevice,
    required this.onRemoveDevice,
    this.onShowGuides,
    this.onRetry,
    this.isLoading = false,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// Active reading app device passwords for this account.
  final List<OpdsDeviceItem> devices;

  /// Called when the user taps Add reading app.
  final VoidCallback onAddDevice;

  /// Called with [OpdsDeviceItem.id] when the user taps Remove on a row.
  final ValueChanged<String> onRemoveDevice;

  /// Called when the user taps Setup instructions; null hides the button.
  final VoidCallback? onShowGuides;

  /// Called when the user taps Try again on an error state; null hides retry.
  final VoidCallback? onRetry;

  /// Whether the initial list is loading.
  final bool isLoading;

  /// Whether a create or revoke action is in flight.
  final bool isWorking;

  /// User-facing error sentence from the app's error helper, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final showLoader = isLoading && devices.isEmpty;

    return Card(
      key: const ValueKey('opds_setup_card'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  QuarkIcons.menu_book_outlined,
                  color: tokens.secondaryForeground,
                ),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Reading apps & e-readers',
                        style: theme.textTheme.titleMedium,
                      ),
                      SizedBox(height: tokens.spacingXs),
                      Text(
                        'Browse and download your books from KOReader, '
                        'Moon+ Reader, Kobo, and other reading apps that '
                        'support OPDS catalogs.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.secondaryForeground,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isLoading && devices.isNotEmpty)
                  const QuarkLoader(size: 20),
              ],
            ),
          ),
          if (showLoader)
            Padding(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: const Center(child: QuarkLoader(size: 20)),
            ),
          if (error != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacingMd,
                0,
                tokens.spacingMd,
                tokens.spacingSm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(QuarkIcons.error_outline, color: tokens.error),
                      SizedBox(width: tokens.spacingSm),
                      Expanded(
                        child: Text(
                          error!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: tokens.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (onRetry != null) ...[
                    SizedBox(height: tokens.spacingSm),
                    OutlinedButton(
                      key: const ValueKey('opds_setup_retry'),
                      onPressed: isLoading ? null : onRetry,
                      child: const Text('Try again'),
                    ),
                  ],
                ],
              ),
            ),
          if (!showLoader && error == null && devices.isEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacingMd,
                0,
                tokens.spacingMd,
                tokens.spacingMd,
              ),
              child: Text(
                'No reading apps connected yet. Add a device to get a catalog '
                'address and a password just for your books.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
            ),
          for (final device in devices) ...[
            const Divider(height: 1),
            ListTile(
              key: ValueKey('opds_setup_device_${device.id}'),
              contentPadding: EdgeInsetsDirectional.only(
                start: tokens.spacingMd,
                end: tokens.spacingSm,
              ),
              minTileHeight: kMinInteractiveDimension,
              minVerticalPadding: tokens.spacingSm,
              horizontalTitleGap: tokens.spacingSm,
              leading: const Icon(QuarkIcons.devices),
              title: Text(
                device.label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
              subtitle: Text(
                '${device.prefix}•••• · Added ${device.createdLabel} · '
                '${device.lastUsedLabel}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
              trailing: IconButton(
                key: ValueKey('opds_setup_remove_${device.id}'),
                icon: const Icon(QuarkIcons.delete_outline),
                tooltip: 'Remove ${device.label}',
                onPressed: isWorking ? null : () => onRemoveDevice(device.id),
              ),
            ),
          ],
          const Divider(height: 1),
          Padding(
            padding: EdgeInsets.all(tokens.spacingSm),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingXs,
              children: [
                if (onShowGuides != null)
                  TextButton(
                    key: const ValueKey('opds_setup_show_guides'),
                    onPressed: isWorking ? null : onShowGuides,
                    child: const Text('Setup instructions'),
                  ),
                FilledButton.icon(
                  key: const ValueKey('opds_setup_add'),
                  onPressed: isWorking ? null : onAddDevice,
                  icon: const Icon(QuarkIcons.add),
                  label: const Text('Add reading app'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

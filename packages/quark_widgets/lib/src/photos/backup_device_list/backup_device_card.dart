import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/backup_device_item.dart';
import '../../theme/quark_tokens.dart';

/// One device in a `BackupDeviceList`: what the Quark can say about it in a
/// sentence, then the facts behind the sentence.
///
/// Key prefixes: `backup_device_<id>` on the card, `backup_device_status_<id>`
/// on the sentence, and `backup_device_forget_<id>` on Remove.
class BackupDeviceCard extends StatelessWidget {
  /// Creates the card for [device].
  const BackupDeviceCard({
    required this.device,
    this.onForget,
    this.isForgetting = false,
    super.key,
  });

  /// The device shown.
  final BackupDeviceItem device;

  /// Called by Remove. Null hides it.
  final VoidCallback? onForget;

  /// Whether a removal is in flight, which disables Remove.
  final bool isForgetting;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final localizations = MaterialLocalizations.of(context);
    final lastCopiedAt = device.lastCopiedAt;
    final newestPhotoAt = device.newestPhotoAt;
    final libraryCount = device.libraryCount;
    final libraryCheckedAt = device.libraryCheckedAt;
    final onForget = this.onForget;
    final (accent, icon, headline, detail) = switch (device.status) {
      BackupDeviceStatus.newerOnDevice => (
        tokens.warning,
        QuarkIcons.warning_amber,
        lastCopiedAt == null
            ? "This device's photos are not yet on the Quark"
            : 'This device has newer photos that are not yet on the Quark',
        lastCopiedAt == null
            ? 'Nothing has been copied from it. Upload its photos from '
                  'Photos to keep them safe at home.'
            : 'They were taken after the last copy. Upload them from Photos '
                  'to keep them safe at home.',
      ),
      BackupDeviceStatus.stale => (
        tokens.warning,
        QuarkIcons.warning_amber,
        lastCopiedAt == null
            ? 'No photos have been copied from this device'
            : 'No photos copied from this device since '
                  '${localizations.formatShortDate(lastCopiedAt)}',
        'Photos taken since then are only on the device. Open Photos on it '
            'to check and copy them.',
      ),
      BackupDeviceStatus.cannotCheck => (
        tokens.mutedForeground,
        QuarkIcons.help_outline,
        "Can't check this device's photo library",
        'The Quark can only see what was copied to it. This device does not '
            'say what else it holds, so it may have photos that were never '
            'copied.',
      ),
      BackupDeviceStatus.upToDate => (
        tokens.success,
        QuarkIcons.check_circle_outline,
        'Nothing new on this device since the last copy',
        'Older photos you chose not to upload are not counted.',
      ),
    };
    final facts = [
      if (lastCopiedAt != null)
        'Last copied to the Quark: '
            '${localizations.formatShortDate(lastCopiedAt)}',
      device.photoCount == 1
          ? '1 photo from this device is on the Quark'
          : '${device.photoCount} photos from this device are on the Quark',
      if (device.photoCount > 0)
        newestPhotoAt == null
            ? 'Newest photo on the Quark: not known yet'
            : 'Newest photo on the Quark: taken '
                  '${localizations.formatShortDate(newestPhotoAt)}',
      if (libraryCount != null && libraryCheckedAt != null)
        '${libraryCount == 1 ? '1 photo' : '$libraryCount photos'} on the '
            'device itself, as of '
            '${localizations.formatShortDate(libraryCheckedAt)}',
    ];
    final muted = TextStyle(fontSize: 13, color: tokens.mutedForeground);

    return Container(
      key: ValueKey('backup_device_${device.id}'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: Color.alphaBlend(accent.withValues(alpha: 0.08), tokens.card),
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingSm,
        children: [
          Text(
            device.isThisDevice ? '${device.name} (this device)' : device.name,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: tokens.foreground,
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingSm,
            children: [
              Icon(icon, size: 20, color: accent),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headline,
                      key: ValueKey('backup_device_status_${device.id}'),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: tokens.foreground,
                      ),
                    ),
                    Text(detail, style: muted),
                  ],
                ),
              ),
            ],
          ),
          for (final fact in facts)
            Text(fact, style: TextStyle(color: tokens.foreground)),
          if (onForget != null)
            Align(
              alignment: Alignment.centerRight,
              child: Tooltip(
                message:
                    'Stop listing this device. Its photos stay on the Quark.',
                child: TextButton.icon(
                  key: ValueKey('backup_device_forget_${device.id}'),
                  onPressed: isForgetting ? null : onForget,
                  icon: const Icon(QuarkIcons.delete_outline, size: 18),
                  label: const Text('Remove from this list'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

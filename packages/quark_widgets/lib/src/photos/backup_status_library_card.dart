import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_tappable.dart';
import '../models/backup_status_device_item.dart';
import '../models/backup_status_library_item.dart';
import '../theme/quark_tokens.dart';

/// Displays backup status for a single photo library or shared album (#3701),
/// such as a phone's personal library, the household shared library, or a
/// shared album.
///
/// Key prefixes: `backup_status_library_card_<id>` on the card,
/// `backup_status_library_headline_<id>` on the headline text, and
/// `backup_status_library_pending_<id>` on the optional pending badge.
///
/// ```dart
/// BackupStatusLibraryCard(
///   library: BackupStatusLibraryItem(
///     id: 'shared_album_1',
///     name: 'Summer trip',
///     kindLabel: 'Shared album',
///     headline: '12 not yet on your Quark',
///     tone: BackupStatusTone.warning,
///     pendingLabel: '12 not yet',
///   ),
///   onTap: () {},
/// );
/// ```
class BackupStatusLibraryCard extends StatelessWidget {
  /// Creates a per-library backup status card for [library].
  const BackupStatusLibraryCard({required this.library, this.onTap, super.key});

  /// The library or shared album status data to render.
  final BackupStatusLibraryItem library;

  /// Called when the user taps this library card (for example to filter the
  /// not-yet list to this library). Null renders the card non-interactive.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final (accent, icon) = switch (library.tone) {
      BackupStatusTone.safe => (
        tokens.success,
        QuarkIcons.check_circle_outline,
      ),
      BackupStatusTone.progress => (
        tokens.primary,
        QuarkIcons.cloud_sync_outlined,
      ),
      BackupStatusTone.warning => (tokens.warning, QuarkIcons.warning_amber),
      BackupStatusTone.error => (tokens.error, QuarkIcons.error_outline),
      BackupStatusTone.info => (tokens.primary, QuarkIcons.info_outline),
      BackupStatusTone.neutral => (
        tokens.mutedForeground,
        QuarkIcons.photo_library,
      ),
    };
    final detail = library.detail;
    final pendingLabel = library.pendingLabel;
    final borderColor = library.selected
        ? tokens.primary
        : accent.withValues(alpha: 0.35);

    return Semantics(
      button: onTap != null,
      selected: library.selected,
      child: QuarkTappable(
        key: ValueKey('backup_status_library_card_${library.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        child: Container(
          padding: EdgeInsets.all(tokens.spacingMd),
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              accent.withValues(alpha: library.selected ? 0.14 : 0.06),
              tokens.card,
            ),
            borderRadius: BorderRadius.circular(tokens.radiusLg),
            border: Border.all(
              color: borderColor,
              width: library.selected ? 1.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingXs,
            children: [
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingXs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    library.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: tokens.foreground,
                    ),
                  ),
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.spacingSm,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.background,
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                      border: Border.all(color: tokens.border),
                    ),
                    child: Text(
                      library.kindLabel,
                      style: TextStyle(
                        fontSize: 11,
                        color: tokens.mutedForeground,
                      ),
                    ),
                  ),
                  if (pendingLabel != null)
                    Container(
                      key: ValueKey(
                        'backup_status_library_pending_${library.id}',
                      ),
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingSm,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(tokens.radiusSm),
                      ),
                      child: Text(
                        pendingLabel,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: accent,
                        ),
                      ),
                    ),
                ],
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: tokens.spacingSm,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(icon, size: 18, color: accent),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          library.headline,
                          key: ValueKey(
                            'backup_status_library_headline_${library.id}',
                          ),
                          style: TextStyle(
                            fontWeight: FontWeight.w500,
                            color: tokens.foreground,
                          ),
                        ),
                        if (detail != null)
                          Text(
                            detail,
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.mutedForeground,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

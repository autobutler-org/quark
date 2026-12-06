import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/format_bytes.dart';
import '../models/account_usage_item.dart';
import '../models/media_usage_item.dart';
import '../theme/quark_tokens.dart';
import 'photo_storage_summary/media_usage_row.dart';
import 'photo_storage_summary/storage_link_row.dart';

/// Where the photo and video space went (#4189): how much photos and videos
/// take on each drive, and for an admin the same per account; then what the
/// trash holds and a way to the duplicates review.
///
/// Holds nothing and fetches nothing: the totals come in already added up,
/// and each link goes out through its callback. Space is never promised:
/// the trash line says what the trash holds, which is only freed once it is
/// emptied.
///
/// Key prefixes: `photo_storage_drive_<id>` on each drive,
/// `photo_storage_account_<id>` on each account and
/// `photo_storage_account_<accountId>_<driveId>` on its drives,
/// `photo_storage_empty` when there is nothing, `photo_storage_trash` on the
/// trash button, and `photo_storage_duplicates` on the duplicates button.
///
/// ```dart
/// PhotoStorageSummary(
///   drives: [MediaUsageItem(id: 'internal', label: 'Internal storage',
///       photoBytes: 10 << 30, photoCount: 4200)],
///   trashBytes: 2 << 30,
///   onOpenTrash: () => context.go('/trash'),
///   onOpenDuplicates: () => context.go('/photos/duplicates'),
/// );
/// ```
class PhotoStorageSummary extends StatelessWidget {
  /// Creates the summary.
  const PhotoStorageSummary({
    required this.drives,
    this.accounts = const [],
    this.trashBytes = 0,
    this.onOpenTrash,
    this.onOpenDuplicates,
    super.key,
  });

  /// The caller's usage on each drive.
  final List<MediaUsageItem> drives;

  /// Each account's usage, shown to an admin. Empty hides the section.
  final List<AccountUsageItem> accounts;

  /// What the trash holds, in bytes. Zero hides the trash line.
  final int trashBytes;

  /// Opens the trash, where it can be emptied. Null hides the trash line.
  final VoidCallback? onOpenTrash;

  /// Opens the duplicates review. Null hides the duplicates line.
  final VoidCallback? onOpenDuplicates;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onOpenTrash = this.onOpenTrash;
    final onOpenDuplicates = this.onOpenDuplicates;
    final heading = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: tokens.mutedForeground,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Your photos and videos', style: heading),
        if (drives.isEmpty)
          Text(
            'No photos or videos yet.',
            key: const ValueKey('photo_storage_empty'),
            style: TextStyle(color: tokens.mutedForeground),
          ),
        for (final drive in drives)
          MediaUsageRow(item: drive, keyPrefix: 'photo_storage_drive'),
        if (accounts.isNotEmpty) ...[
          SizedBox(height: tokens.spacingMd),
          Text('By account', style: heading),
          for (final account in accounts)
            Padding(
              key: ValueKey('photo_storage_account_${account.id}'),
              padding: EdgeInsets.only(top: tokens.spacingSm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    account.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: tokens.foreground,
                    ),
                  ),
                  for (final drive in account.drives)
                    MediaUsageRow(
                      item: drive,
                      keyPrefix: 'photo_storage_account_${account.id}',
                    ),
                ],
              ),
            ),
        ],
        if ((trashBytes > 0 && onOpenTrash != null) || onOpenDuplicates != null)
          SizedBox(height: tokens.spacingMd),
        if (trashBytes > 0 && onOpenTrash != null)
          StorageLinkRow(
            icon: QuarkIcons.delete_outline,
            title: '${formatBytes(trashBytes)} in the trash',
            detail: 'The space comes back once the trash is emptied.',
            actionLabel: 'Open trash',
            buttonKey: const ValueKey('photo_storage_trash'),
            onPressed: onOpenTrash,
          ),
        if (onOpenDuplicates != null) ...[
          SizedBox(height: tokens.spacingSm),
          StorageLinkRow(
            icon: QuarkIcons.content_copy,
            title: 'Duplicates',
            detail: 'Photos saved more than once.',
            actionLabel: 'Review',
            buttonKey: const ValueKey('photo_storage_duplicates'),
            onPressed: onOpenDuplicates,
          ),
        ],
      ],
    );
  }
}

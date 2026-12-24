import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/format_bytes.dart';
import '../theme/quark_tokens.dart';

/// Plain-words storage usage bar for books saved on this device (#4920):
/// shows how many books are kept, how much space they use (and the soft cap
/// when set), a determinate usage meter, and an optional **Remove all** action.
///
/// Key prefixes: `book_offline_storage_bar` on the outer bar,
/// `book_offline_storage_progress` on the usage bar, and
/// `book_offline_storage_remove_all` on the **Remove all** button.
///
/// ```dart
/// BookOfflineStorageBar(
///   bookCount: 3,
///   usedBytes: 44564480,
///   limitBytes: 2 * 1024 * 1024 * 1024,
///   summary: '3 books · 42.5 MB of 2 GB used on this phone',
///   onRemoveAll: confirmRemoveAll,
/// );
/// ```
class BookOfflineStorageBar extends StatelessWidget {
  /// Creates a storage usage summary bar.
  const BookOfflineStorageBar({
    required this.bookCount,
    required this.usedBytes,
    this.limitBytes,
    this.summary,
    this.onRemoveAll,
    super.key,
  });

  /// Number of books currently saved on this device.
  final int bookCount;

  /// Total bytes used by saved books on disk.
  final int usedBytes;

  /// Optional soft storage limit in bytes; when positive, shows a determinate
  /// usage bar.
  final int? limitBytes;

  /// Optional caller-supplied plain-words summary. Defaults to a concise
  /// generated summary from [bookCount], [usedBytes], and [limitBytes].
  final String? summary;

  /// Optional callback for **Remove all**; null or empty [bookCount] hides the
  /// button.
  final VoidCallback? onRemoveAll;

  String get _resolvedSummary {
    final custom = summary;
    if (custom != null && custom.isNotEmpty) return custom;
    if (bookCount <= 0) return 'No books saved on this phone.';
    final booksLabel = bookCount == 1 ? '1 book' : '$bookCount books';
    final used = formatBytes(usedBytes);
    final limit = limitBytes;
    if (limit != null && limit > 0) {
      return '$booksLabel · $used of ${formatBytes(limit)} used on this phone';
    }
    return '$booksLabel · $used used on this phone';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final limit = limitBytes;
    final hasLimit = limit != null && limit > 0;
    final fraction = hasLimit ? (usedBytes / limit).clamp(0.0, 1.0) : 0.0;
    final removeAll = bookCount > 0 ? onRemoveAll : null;

    return Container(
      key: const ValueKey('book_offline_storage_bar'),
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm,
      ),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: tokens.spacingXs,
        children: [
          Row(
            spacing: tokens.spacingSm,
            children: [
              Icon(QuarkIcons.storage, size: 18, color: tokens.mutedForeground),
              Expanded(
                child: Text(
                  _resolvedSummary,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: tokens.foreground,
                  ),
                ),
              ),
              if (removeAll != null)
                TextButton(
                  key: const ValueKey('book_offline_storage_remove_all'),
                  onPressed: removeAll,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(
                      kMinInteractiveDimension,
                      kMinInteractiveDimension,
                    ),
                  ),
                  child: const Text('Remove all'),
                ),
            ],
          ),
          if (hasLimit && bookCount > 0)
            ClipRRect(
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              child: LinearProgressIndicator(
                key: const ValueKey('book_offline_storage_progress'),
                value: fraction,
                minHeight: 4,
                color: fraction >= 0.9 ? tokens.error : tokens.primary,
                backgroundColor: tokens.border,
              ),
            ),
        ],
      ),
    );
  }
}

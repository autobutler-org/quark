import 'package:material_ui/material_ui.dart';

import '../../core/format_bytes.dart';
import '../../models/media_usage_item.dart';
import '../../theme/quark_tokens.dart';

/// One place in a `PhotoStorageSummary`, such as a drive: its name, then how
/// much space photos and videos take there and how many of each.
///
/// Key prefix: `<keyPrefix>_<id>` on the row, where the summary picks the
/// prefix.
///
/// ```dart
/// MediaUsageRow(
///   keyPrefix: 'photo_storage_drive',
///   item: MediaUsageItem(id: 'internal', label: 'Internal storage'),
/// );
/// ```
class MediaUsageRow extends StatelessWidget {
  /// Creates the row for [item].
  const MediaUsageRow({required this.item, required this.keyPrefix, super.key});

  /// The usage shown.
  final MediaUsageItem item;

  /// The start of the row's key, before the item's id.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final detail = TextStyle(fontSize: 13, color: tokens.mutedForeground);
    return Padding(
      key: ValueKey('${keyPrefix}_${item.id}'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            item.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.foreground,
            ),
          ),
          Text(
            'Photos: ${formatBytes(item.photoBytes)} · '
            '${_count(item.photoCount, 'photo')}',
            style: detail,
          ),
          Text(
            'Videos: ${formatBytes(item.videoBytes)} · '
            '${_count(item.videoCount, 'video')}',
            style: detail,
          ),
        ],
      ),
    );
  }

  static String _count(int n, String noun) =>
      '$n ${n == 1 ? noun : '${noun}s'}';
}

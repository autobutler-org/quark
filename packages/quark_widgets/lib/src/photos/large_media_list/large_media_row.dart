import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/format_bytes.dart';
import '../../models/large_media_item.dart';
import '../../theme/quark_tokens.dart';

/// One item in a `LargeMediaList`: its thumbnail, name, size, date and
/// folder. Tapping the row opens the item; the circle at its end marks it
/// for deletion.
///
/// Key prefixes: `large_media_<id>` on the row and `large_media_select_<id>`
/// on the circle.
///
/// ```dart
/// LargeMediaRow(
///   item: item,
///   selected: false,
///   thumbnail: thumbnailFor(item),
///   onOpen: () => open(item.id),
///   onToggle: () => toggle(item.id),
/// );
/// ```
class LargeMediaRow extends StatelessWidget {
  /// Creates the row for [item].
  const LargeMediaRow({
    required this.item,
    required this.selected,
    required this.thumbnail,
    required this.onOpen,
    required this.onToggle,
    super.key,
  });

  /// The item shown.
  final LargeMediaItem item;

  /// Whether it is marked for deletion.
  final bool selected;

  /// The item's thumbnail, built by the caller.
  final Widget thumbnail;

  /// Called when the row is tapped.
  final VoidCallback onOpen;

  /// Called when the circle is tapped.
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final date = MaterialLocalizations.of(
      context,
    ).formatMediumDate(item.modified);
    return InkWell(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: ValueKey('large_media_${item.id}'),
      onTap: onOpen,
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              child: SizedBox(width: 56, height: 56, child: thumbnail),
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (item.isVideo) ...[
                        Icon(
                          QuarkIcons.video_file_outlined,
                          size: 16,
                          color: tokens.mutedForeground,
                        ),
                        SizedBox(width: tokens.spacingXs),
                      ],
                      Expanded(
                        child: Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: tokens.foreground,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Text(
                    '${formatBytes(item.sizeBytes)} · $date',
                    style: TextStyle(fontSize: 13, color: tokens.foreground),
                  ),
                  Text(
                    item.location,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: tokens.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: ValueKey('large_media_select_${item.id}'),
              tooltip: selected ? 'Unmark' : 'Mark for deletion',
              onPressed: onToggle,
              icon: Icon(
                selected
                    ? QuarkIcons.radio_button_checked
                    : QuarkIcons.radio_button_unchecked,
                color: selected ? tokens.error : tokens.mutedForeground,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

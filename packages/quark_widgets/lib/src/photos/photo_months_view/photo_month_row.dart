import 'package:material_ui/material_ui.dart';

import '../../core/quark_tappable.dart';
import '../../models/photo_item.dart';
import '../../models/photo_timeline_month.dart';
import '../../theme/quark_tokens.dart';
import '../photo_timeline/photo_count_label.dart';

/// One month in a `PhotoMonthsView`: its name and count over a single row of
/// [slots] small square tiles, the whole of it one tap target.
///
/// The tiles are the month's first photos on hand. A slot the month has a
/// photo for but that photo is not loaded yet is a plain card, and a slot past
/// the month's count stays empty, so every row lines up whatever it holds.
///
/// Key: `photo_month_<id>`, set by the view.
///
/// ```dart
/// PhotoMonthRow(
///   month: march2025,
///   slots: 6,
///   thumbnailBuilder: buildThumbnail,
///   onTap: () => zoomInto(march2025),
/// );
/// ```
class PhotoMonthRow extends StatelessWidget {
  /// Creates the row for [month].
  const PhotoMonthRow({
    required this.month,
    required this.slots,
    required this.thumbnailBuilder,
    required this.onTap,
    super.key,
  });

  /// The month the row shows.
  final PhotoTimelineMonth month;

  /// How many tiles fit across the row.
  final int slots;

  /// Builds each photo's thumbnail.
  final Widget Function(BuildContext context, PhotoItem item) thumbnailBuilder;

  /// Called when the row is tapped, or activated from the keyboard.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final gap = tokens.spacingXs / 2;
    final countText = photoCountLabel(month.count);
    final tiles = <Widget>[];
    for (var i = 0; i < slots; i++) {
      if (i > 0) tiles.add(SizedBox(width: gap));
      final Widget tile;
      if (i < month.photos.length) {
        tile = thumbnailBuilder(context, month.photos[i]);
      } else if (i < month.count) {
        tile = ColoredBox(color: tokens.card);
      } else {
        tile = const SizedBox.shrink();
      }
      tiles.add(
        Expanded(
          child: AspectRatio(aspectRatio: 1, child: ClipRect(child: tile)),
        ),
      );
    }

    return Semantics(
      button: true,
      label: '${month.label}, $countText',
      child: QuarkTappable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        child: ExcludeSemantics(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: gap,
              vertical: tokens.spacingXs,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.spacingSm,
                    vertical: tokens.spacingXs,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          month.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: tokens.foreground,
                          ),
                        ),
                      ),
                      SizedBox(width: tokens.spacingSm),
                      Text(
                        countText,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 12,
                          color: tokens.mutedForeground,
                        ),
                      ),
                    ],
                  ),
                ),
                Row(children: tiles),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

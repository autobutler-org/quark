import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import 'music_history_item.dart';
import 'music_history_row/music_history_card.dart';
import 'music_track_item.dart';

/// A horizontal strip of music history cards ("Recently played" or "Most
/// played"), scrolling sideways when cards overflow the viewport width.
///
/// With no [items], the widget takes no space so callers can place it above
/// a track list unconditionally.
///
/// Key prefixes: `<keyPrefix>_section` on the strip container and
/// `<keyPrefix>_<id>` on each tappable card.
///
/// ```dart
/// MusicHistoryRow(
///   title: 'Recently played',
///   icon: QuarkIcons.history,
///   keyPrefix: 'music_recent',
///   items: items,
///   onTap: (item) => openTrack(item.track),
/// );
/// ```
class MusicHistoryRow extends StatelessWidget {
  /// Creates a titled history strip for [items].
  const MusicHistoryRow({
    required this.title,
    required this.icon,
    required this.keyPrefix,
    required this.items,
    required this.onTap,
    this.coverBuilder,
    this.showPlayCount = false,
    super.key,
  });

  /// Section heading text, e.g. `'Recently played'` or `'Most played'`.
  final String title;

  /// Leading icon shown beside [title].
  final IconData icon;

  /// Prefix used to build deterministic `ValueKey`s for the section and cards.
  final String keyPrefix;

  /// The history entries to render in order.
  final List<MusicHistoryItem> items;

  /// Called with the tapped entry.
  final ValueChanged<MusicHistoryItem> onTap;

  /// Builds a cover widget for a track, or returns null for the placeholder.
  final WidgetBuilder? Function(MusicTrackItem track)? coverBuilder;

  /// Whether cards display each track's play count.
  final bool showPlayCount;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      key: ValueKey('${keyPrefix}_section'),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colorScheme.outline)),
      ),
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingSm,
        tokens.spacingMd,
        tokens.spacingMd,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: tokens.spacingSm,
        children: [
          Semantics(
            header: true,
            child: Row(
              spacing: 6,
              children: [
                Icon(icon, size: 14, color: tokens.mutedForeground),
                Flexible(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: tokens.mutedForeground,
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacingSm,
              children: [
                for (final item in items)
                  MusicHistoryCard(
                    item: item,
                    keyPrefix: keyPrefix,
                    coverBuilder: coverBuilder?.call(item.track),
                    showPlayCount: showPlayCount,
                    onTap: () => onTap(item),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

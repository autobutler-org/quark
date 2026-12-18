import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/continue_watching_item.dart';
import '../theme/quark_tokens.dart';
import 'continue_watching_row/continue_watching_card.dart';

/// A "Continue watching" or "Continue listening" strip: one card per item a
/// person started and has not finished, in the order given, scrolling sideways
/// when they do not fit.
///
/// Each card shows the title, an optional subtitle, a bar for how far in the
/// item is, and how much is left. Tapping one calls [onOpen] with its item;
/// the caller opens it. With no [items] the row takes no space at all, so a
/// caller can always place it and let the data decide.
///
/// Key prefixes: `<keyPrefix>_row` on the strip and `<keyPrefix>_<id>` on each
/// card, with [keyPrefix] `continue_watching` by default.
///
/// ```dart
/// ContinueWatchingRow(
///   items: [
///     ContinueWatchingItem(
///       id: 'Movies/Heist.mp4',
///       title: 'Heist.mp4',
///       subtitle: 'Movies',
///       position: Duration(minutes: 41),
///       duration: Duration(minutes: 118),
///     ),
///   ],
///   onOpen: (item) => openVideo(item.id),
/// )
/// ```
class ContinueWatchingRow extends StatelessWidget {
  /// Creates the row for [items], opening one with [onOpen].
  const ContinueWatchingRow({
    required this.items,
    required this.onOpen,
    this.title = 'Continue watching',
    this.icon = QuarkIcons.play_arrow,
    this.keyPrefix = 'continue_watching',
    super.key,
  });

  /// The items to offer, most recently played first.
  final List<ContinueWatchingItem> items;

  /// Called with the item whose card was tapped.
  final ValueChanged<ContinueWatchingItem> onOpen;

  /// The heading over the strip.
  final String title;

  /// The glyph beside [title] and on each card.
  final IconData icon;

  /// Prefix for the strip and card keys, so two strips on one page stay
  /// distinct.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      key: ValueKey('${keyPrefix}_row'),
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
          // A row in a scroll view rather than a sized ListView, so the strip
          // is as tall as its cards at the current text size (#2606). The
          // caller caps the list, so building it whole costs little.
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacingSm,
              children: [
                for (final item in items)
                  ContinueWatchingCard(
                    item: item,
                    icon: icon,
                    keyPrefix: keyPrefix,
                    onTap: () => onOpen(item),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

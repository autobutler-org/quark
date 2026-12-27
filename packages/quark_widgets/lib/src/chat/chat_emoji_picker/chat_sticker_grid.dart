import 'package:material_ui/material_ui.dart';

import '../../models/chat_sticker_item.dart';
import '../../theme/quark_tokens.dart';
import '../chat_sticker_image.dart';

/// The scrollable stickers of a [ChatEmojiPicker]'s Stickers tab (#4410),
/// under a heading for each [ChatStickerItem.group].
///
/// Each sticker is a large button, about 96dp across, with its name as its
/// tooltip. An empty [stickers] says "No stickers match" instead of an empty
/// grid.
///
/// A part of `ChatEmojiPicker`, tested through it.
///
/// Key prefixes: `sticker_<id>` on each sticker.
class ChatStickerGrid extends StatelessWidget {
  /// Creates the grid of [stickers].
  const ChatStickerGrid({
    required this.stickers,
    required this.onPick,
    super.key,
  });

  /// The stickers to draw, in catalog order. Consecutive entries that share
  /// a [ChatStickerItem.group] are drawn under one heading.
  final List<ChatStickerItem> stickers;

  /// Called with the sticker that was tapped.
  final ValueChanged<ChatStickerItem> onPick;

  /// The widest a sticker's button grows; the grid fits as many as it can.
  static const double tileExtent = 96;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    if (stickers.isEmpty) {
      return Center(
        child: Text(
          'No stickers match',
          style: TextStyle(color: tokens.mutedForeground),
        ),
      );
    }

    final slivers = <Widget>[];
    var start = 0;
    for (var i = 1; i <= stickers.length; i++) {
      if (i != stickers.length && stickers[i].group == stickers[start].group) {
        continue;
      }
      final slice = stickers.sublist(start, i);
      slivers
        ..add(
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacingSm,
                tokens.spacingSm,
                tokens.spacingSm,
                tokens.spacingXs,
              ),
              child: Text(
                slice.first.group,
                style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
              ),
            ),
          ),
        )
        ..add(
          SliverGrid(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: tileExtent,
            ),
            delegate: SliverChildBuilderDelegate((context, index) {
              final sticker = slice[index];
              return Tooltip(
                message: sticker.name,
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('sticker_${sticker.id}'),
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                  onTap: () => onPick(sticker),
                  child: Padding(
                    padding: EdgeInsets.all(tokens.spacingXs),
                    child: LayoutBuilder(
                      builder: (context, constraints) => ChatStickerImage(
                        sticker: sticker,
                        size: constraints.biggest.shortestSide,
                      ),
                    ),
                  ),
                ),
              );
            }, childCount: slice.length),
          ),
        );
      start = i;
    }

    return CustomScrollView(slivers: slivers);
  }
}

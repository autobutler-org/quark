import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';
import '../chat_emoji_catalog.dart';
import '../chat_household_emoji_image.dart';

/// The scrollable emoji of a [ChatEmojiPicker], grouped by catalog section.
///
/// The [household]'s own emoji (#5366) come first, under [householdHeader].
/// With no emoji of either kind it says "No matches" instead of an empty
/// grid. Each emoji is at least a 48dp button. With [onRemoveHousehold] set,
/// a tap on a household emoji asks to remove it instead of picking it, and
/// each carries an x.
///
/// Key prefixes: `message_react_<messageId>_<emoji>` on each emoji, whose
/// `<emoji>` is `:<name>:` for a household one, and
/// `household_emoji_remove_<name>` on one that a tap removes.
class ChatEmojiGrid extends StatelessWidget {
  /// Creates the grid of [emoji] for message [messageId].
  const ChatEmojiGrid({
    required this.messageId,
    required this.emoji,
    required this.onPick,
    this.household = const {},
    this.householdHeader,
    this.onRemoveHousehold,
    super.key,
  });

  /// The message the reaction is for, which each key carries.
  final String messageId;

  /// The emoji to draw, in catalog order. Consecutive entries that share a
  /// [ChatEmoji.group] are drawn under one heading.
  final List<ChatEmoji> emoji;

  /// Called with the emoji that was tapped.
  final ValueChanged<String> onPick;

  /// The household's own emoji by name, each with its picture.
  final Map<String, ImageProvider> household;

  /// Drawn above [household], and on its own when there is none.
  final Widget? householdHeader;

  /// Called with the name of the household emoji tapped, to remove it. Null
  /// picks it.
  final ValueChanged<String>? onRemoveHousehold;

  /// A grid of [count] 48dp tiles built by [tile].
  static Widget _tiles(int count, Widget Function(int index) tile) =>
      SliverGrid(
        gridDelegate: const _MinTileWidthGridDelegate(
          minTileWidth: 48,
          mainAxisExtent: 48,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, index) => tile(index),
          childCount: count,
        ),
      );

  static final ButtonStyle _tileStyle = IconButton.styleFrom(
    padding: EdgeInsets.zero,
    minimumSize: const Size(48, 48),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final householdHeader = this.householdHeader;
    if (emoji.isEmpty && household.isEmpty && householdHeader == null) {
      return Center(
        child: Text(
          'No matches',
          style: TextStyle(color: tokens.mutedForeground),
        ),
      );
    }

    final onRemoveHousehold = this.onRemoveHousehold;
    final names = household.keys.toList();
    final slivers = <Widget>[
      if (householdHeader != null) SliverToBoxAdapter(child: householdHeader),
      _tiles(names.length, (index) {
        final name = names[index];
        final image = ChatHouseholdEmojiImage(
          name: name,
          image: household[name]!,
          size: 28,
        );
        return onRemoveHousehold == null
            ? IconButton(
                key: ValueKey('message_react_${messageId}_:$name:'),
                tooltip: name,
                padding: EdgeInsets.zero,
                style: _tileStyle,
                onPressed: () => onPick(':$name:'),
                icon: image,
              )
            : IconButton(
                key: ValueKey('household_emoji_remove_$name'),
                tooltip: 'Remove $name',
                padding: EdgeInsets.zero,
                style: _tileStyle,
                onPressed: () => onRemoveHousehold(name),
                icon: Badge(
                  backgroundColor: tokens.error,
                  label: Icon(
                    QuarkIcons.close,
                    size: 10,
                    color: tokens.errorForeground,
                  ),
                  child: image,
                ),
              );
      }),
    ];
    var start = 0;
    for (var i = 1; i <= emoji.length; i++) {
      if (i != emoji.length && emoji[i].group == emoji[start].group) continue;
      final group = emoji[start].group;
      final slice = emoji.sublist(start, i);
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
                group,
                style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
              ),
            ),
          ),
        )
        ..add(
          _tiles(slice.length, (index) {
            final item = slice[index];
            return IconButton(
              key: ValueKey('message_react_${messageId}_${item.emoji}'),
              tooltip: item.name,
              padding: EdgeInsets.zero,
              style: _tileStyle,
              onPressed: () => onPick(item.emoji),
              icon: Text(item.emoji, style: const TextStyle(fontSize: 22)),
            );
          }),
        );
      start = i;
    }

    return CustomScrollView(slivers: slivers);
  }
}

/// Fits as many columns of at least [minTileWidth] pixels as the viewport holds
/// so every emoji tap target meets the 48dp accessibility minimum.
class _MinTileWidthGridDelegate extends SliverGridDelegate {
  const _MinTileWidthGridDelegate({
    required this.minTileWidth,
    required this.mainAxisExtent,
  });

  final double minTileWidth;
  final double mainAxisExtent;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final crossAxisCount = (constraints.crossAxisExtent / minTileWidth)
        .floor()
        .clamp(1, 1000);
    final tileWidth = constraints.crossAxisExtent / crossAxisCount;
    return SliverGridRegularTileLayout(
      crossAxisCount: crossAxisCount,
      mainAxisStride: mainAxisExtent,
      crossAxisStride: tileWidth,
      childMainAxisExtent: mainAxisExtent,
      childCrossAxisExtent: tileWidth,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(_MinTileWidthGridDelegate oldDelegate) =>
      oldDelegate.minTileWidth != minTileWidth ||
      oldDelegate.mainAxisExtent != mainAxisExtent;
}

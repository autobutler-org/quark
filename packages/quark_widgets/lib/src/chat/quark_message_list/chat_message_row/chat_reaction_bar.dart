import 'package:material_ui/material_ui.dart';

import '../../../models/chat_reaction_item.dart';
import '../../../theme/quark_tokens.dart';
import '../../chat_emoji.dart';
import 'chat_message_body/chat_inline_emoji.dart';

/// A message's reactions under its body: one chip per emoji with its count,
/// highlighted where the signed-in account reacted.
///
/// Tapping a chip fires [onToggle] with its emoji, which the caller reads as
/// "add mine" or "take mine back" from [ChatReactionItem.reactedByMe]. With
/// no [onToggle] the chips only show. A row of reactions stands 48dp tall.
/// With [touchTargets] each chip answers taps across that 48dp square, the
/// minimum touch target (#2605); without, for a pointer, only on itself.
///
/// A reaction that is `:name:` of one of [householdEmoji] (#5366) is drawn as
/// its picture and read by its name. Any other `:name:` is text.
///
/// A part of `ChatMessageRow`, tested through `QuarkMessageList`.
///
/// Key prefix: `message_reaction_<messageId>_<emoji>` on each chip.
class ChatReactionBar extends StatelessWidget {
  /// Creates the chips for [reactions] on message [messageId].
  const ChatReactionBar({
    required this.messageId,
    required this.reactions,
    this.onToggle,
    this.touchTargets = true,
    this.householdEmoji = const {},
    super.key,
  });

  /// The message the reactions are on, which the chips' keys carry.
  final String messageId;

  /// The reactions, one per emoji, in order.
  final List<ChatReactionItem> reactions;

  /// Called with a chip's emoji when it is tapped. Null leaves the chips
  /// inert.
  final ValueChanged<String>? onToggle;

  /// Whether the 48dp square around a chip takes taps as the chip does.
  final bool touchTargets;

  /// The household's own emoji by name, each with its picture.
  final Map<String, ImageProvider> householdEmoji;

  /// A chip's font size.
  static const double _fontSize = 13;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onToggle = this.onToggle;
    VoidCallback? toggle(ChatReactionItem reaction) =>
        onToggle == null ? null : () => onToggle(reaction.emoji);
    String? household(ChatReactionItem reaction) =>
        ChatEmojis.householdReaction(reaction.emoji, householdEmoji.keys);
    InlineSpan emoji(ChatReactionItem reaction) =>
        switch (household(reaction)) {
          null => TextSpan(text: reaction.emoji),
          final name => WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: ChatInlineEmoji(
              name: name,
              text: reaction.emoji,
              image: householdEmoji[name]!,
              size: _fontSize * ChatInlineEmoji.scale,
            ),
          ),
        };
    Widget chip(ChatReactionItem reaction) => Material(
      key: ValueKey('message_reaction_${messageId}_${reaction.emoji}'),
      color: reaction.reactedByMe
          ? tokens.primary.withValues(alpha: 0.16)
          : tokens.card,
      shape: StadiumBorder(
        side: BorderSide(
          color: reaction.reactedByMe ? tokens.primary : tokens.border,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: toggle(reaction),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingSm,
            vertical: 2,
          ),
          child: Text.rich(
            TextSpan(
              children: [
                emoji(reaction),
                TextSpan(text: ' ${reaction.count}'),
              ],
            ),
            style: TextStyle(
              fontSize: _fontSize,
              color: reaction.reactedByMe ? tokens.primary : tokens.foreground,
            ),
          ),
        ),
      ),
    );
    Widget announced(ChatReactionItem reaction, Widget child) => Semantics(
      // Its own node: merged into the message's, a click anywhere on the
      // message would be a click on this in a browser.
      container: true,
      button: onToggle != null,
      selected: reaction.reactedByMe,
      label:
          '${household(reaction) ?? reaction.emoji} ${reaction.count}'
          '${reaction.reactedByMe ? ', including you' : ''}',
      excludeSemantics: true,
      // Excluding the child's semantics drops its tap too, so the node
      // carries its own, or a screen reader cannot press it (#2603).
      onTap: toggle(reaction),
      child: child,
    );
    Widget square(Widget child) => ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: kMinInteractiveDimension,
        minHeight: kMinInteractiveDimension,
      ),
      child: Center(widthFactor: 1, child: child),
    );
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacingXs),
      child: Wrap(
        spacing: tokens.spacingXs,
        runSpacing: tokens.spacingXs,
        children: [
          for (final reaction in reactions)
            touchTargets
                ? announced(
                    reaction,
                    MouseRegion(
                      cursor: onToggle != null
                          ? SystemMouseCursors.click
                          : MouseCursor.defer,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: toggle(reaction),
                        child: square(chip(reaction)),
                      ),
                    ),
                  )
                : square(announced(reaction, chip(reaction))),
        ],
      ),
    );
  }
}

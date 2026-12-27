import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import 'chat_emoji.dart';
import 'chat_household_emoji_image.dart';

/// The emoji whose `:shortcode` or name matches what is being typed, as a
/// short list to pick one from (#4409).
///
/// Each of [suggestions] is a row with the emoji, `:shortcode:`, and Unicode
/// name; a tap fires [onSelect] with the suggestion. [highlighted] is the
/// shortcode of the row the keyboard is on, drawn on a tint of the primary
/// color, so a caller that moves through the list with the arrow keys shows
/// where it is. Which emoji match what was typed, and which is highlighted,
/// are the caller's: `QuarkMessageComposer` shows this above its field while
/// the caret is in a `:shortcode`.
///
/// A suggestion of a household emoji (#5366), whose emoji is its `:name:`, is
/// drawn with the picture [householdEmoji] has for it.
///
/// The list is as tall as its rows up to [maxHeight], then scrolls. With no
/// [suggestions] it takes no space. Nothing animates.
///
/// Key prefixes: `emoji_suggestions` on the list and
/// `emoji_suggestion_<shortcode>` on each row.
///
/// ```dart
/// QuarkEmojiSuggestions(
///   suggestions: const [
///     (shortcode: 'tada', emoji: '🎉', name: 'party popper'),
///     (shortcode: 'thumbsup', emoji: '👍', name: 'thumbs up'),
///   ],
///   highlighted: 'tada',
///   onSelect: (suggestion) => insertEmoji(suggestion.emoji),
/// );
/// ```
class QuarkEmojiSuggestions extends StatelessWidget {
  /// Creates the list of [suggestions] to pick an emoji from.
  const QuarkEmojiSuggestions({
    required this.suggestions,
    required this.onSelect,
    this.highlighted,
    this.householdEmoji = const {},
    this.maxHeight = 240,
    super.key,
  });

  /// The emoji suggestions to offer, in the order to show them.
  final List<ChatEmojiSuggestion> suggestions;

  /// The household's own emoji by name, each with a picture already on this
  /// device.
  final Map<String, ImageProvider> householdEmoji;

  /// Called with the suggestion of the row that was tapped.
  final ValueChanged<ChatEmojiSuggestion> onSelect;

  /// The shortcode of the row the keyboard is on. Null, or a shortcode not in
  /// [suggestions], highlights nothing.
  final String? highlighted;

  /// How tall the list grows before it scrolls.
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    if (suggestions.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    return Material(
      key: const ValueKey('emoji_suggestions'),
      color: tokens.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            for (final suggestion in suggestions)
              InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('emoji_suggestion_${suggestion.shortcode}'),
                onTap: () => onSelect(suggestion),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  color: suggestion.shortcode == highlighted
                      ? tokens.primary.withValues(alpha: 0.14)
                      : null,
                  padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
                  child: Row(
                    children: [
                      switch (householdEmoji[suggestion.shortcode]) {
                        final image?
                            when suggestion.emoji ==
                                ':${suggestion.shortcode}:' =>
                          ChatHouseholdEmojiImage(
                            name: suggestion.shortcode,
                            image: image,
                            size: 24,
                          ),
                        _ => Text(
                          suggestion.emoji,
                          style: const TextStyle(fontSize: 20),
                        ),
                      },
                      SizedBox(width: tokens.spacingSm),
                      Flexible(
                        child: Text(
                          ':${suggestion.shortcode}:',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: tokens.cardForeground),
                        ),
                      ),
                      SizedBox(width: tokens.spacingSm),
                      Expanded(
                        child: Text(
                          suggestion.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: tokens.mutedForeground),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

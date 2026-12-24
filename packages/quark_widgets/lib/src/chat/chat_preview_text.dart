import 'package:material_ui/material_ui.dart';

import 'chat_emoji.dart';
import 'quark_message_list/chat_message_row/chat_message_body/chat_inline_emoji.dart';

/// A short preview of a chat message, such as the channel list's or a
/// reply's quote: [text] as it is, with each `:name:` that names one of
/// [householdEmoji] (#5366) drawn as its picture and read out by its name.
///
/// It is cut with an ellipsis after [maxLines], and a picture makes no line
/// taller. A name with no picture stays text. The pictures are already on
/// this device, so showing a preview fetches nothing.
///
/// It has no keys: the row or bar it is part of does.
///
/// ```dart
/// ChatPreviewText('look :our-dog:', householdEmoji: controller.emoji);
/// ```
class ChatPreviewText extends StatelessWidget {
  /// Creates the preview [text].
  const ChatPreviewText(
    this.text, {
    this.householdEmoji = const {},
    this.maxLines = 1,
    this.style,
    super.key,
  });

  /// What to show. Markup in it is not read.
  // ponytail: a preview has lost what was code, so a name in code is drawn
  // too; keep the ranges in ChatMarkdown.oneLine if that ever matters.
  final String text;

  /// The household's own emoji by name, each with its picture.
  final Map<String, ImageProvider> householdEmoji;

  /// The most lines shown.
  final int maxLines;

  /// The text's style, over the default one.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final fontSize = DefaultTextStyle.of(context).style.merge(style).fontSize;
    final spans = <InlineSpan>[];
    var at = 0;
    for (final emoji in ChatEmojis.householdIn(text, householdEmoji.keys)) {
      spans
        ..add(TextSpan(text: text.substring(at, emoji.start)))
        ..add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: ChatInlineEmoji(
              name: emoji.name,
              text: text.substring(emoji.start, emoji.end),
              image: householdEmoji[emoji.name]!,
              size: (fontSize ?? 14) * ChatInlineEmoji.scale,
            ),
          ),
        );
      at = emoji.end;
    }
    return Text.rich(
      TextSpan(
        text: spans.isEmpty ? text : null,
        children: spans.isEmpty
            ? null
            : [...spans, TextSpan(text: text.substring(at))],
      ),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}

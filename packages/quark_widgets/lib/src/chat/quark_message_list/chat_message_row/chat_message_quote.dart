import 'package:material_ui/material_ui.dart';

import '../../../models/chat_quote_item.dart';
import '../../../theme/quark_tokens.dart';
import '../../chat_markdown.dart';
import '../../chat_preview_text.dart';
import '../../chat_sticker_image.dart';

/// The message a reply quotes, above the reply's body (#2426): its author
/// and one line of its text behind a bar in the primary color. The text is
/// shown without its Markdown (see [ChatMarkdown.oneLine]), so a quote of
/// `**lunch?**` reads `lunch?`. A quoted sticker (#4410) shows a small
/// picture of it beside its name.
///
/// A quote with no text, one that was deleted, is waiting for its key or
/// isn't loaded, reads [unavailableText] instead, so nothing of it leaks
/// and nothing fails. A tap fires [onTap], which goes to the quoted message;
/// null leaves the quote inert. The whole quote is one 48dp-tall target.
///
/// A part of `ChatMessageRow`, tested through `QuarkMessageList`.
///
/// Key prefix: `message_quote_<replyId>` on the quote.
class ChatMessageQuote extends StatelessWidget {
  /// Creates the quote [quote] on reply [replyId].
  const ChatMessageQuote({
    required this.replyId,
    required this.quote,
    this.onTap,
    this.householdEmoji = const {},
    super.key,
  });

  /// The id of the reply the quote sits on, which its key carries.
  final String replyId;

  /// The quoted message.
  final ChatQuoteItem quote;

  /// Goes to the quoted message. Null leaves the quote inert.
  final VoidCallback? onTap;

  /// The household's own emoji by name (#5366), each with its picture, drawn in
  /// the quoted text.
  final Map<String, ImageProvider> householdEmoji;

  /// Read in place of a quoted message that can't be shown.
  static const String unavailableText = 'Original message unavailable';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final text = quote.text;
    final author = quote.authorName;
    final sticker = text == null ? null : quote.sticker;
    return Semantics(
      // Its own node: merged into the message's, a click anywhere on the
      // message would be a click on this in a browser.
      container: true,
      button: onTap != null,
      label: 'Quoted message',
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: ValueKey('message_quote_$replyId'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          child: Container(
            margin: EdgeInsets.only(top: tokens.spacingXs),
            padding: EdgeInsetsDirectional.only(start: tokens.spacingSm),
            decoration: BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(color: tokens.primary, width: 3),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (sticker != null) ...[
                  ChatStickerImage(sticker: sticker, size: 36),
                  SizedBox(width: tokens.spacingSm),
                ],
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (author != null)
                        Text(
                          author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.foreground,
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                          ),
                        ),
                      ChatPreviewText(
                        text == null
                            ? unavailableText
                            : ChatMarkdown.oneLine(text),
                        householdEmoji: householdEmoji,
                        style: TextStyle(
                          color: tokens.mutedForeground,
                          fontStyle: text == null ? FontStyle.italic : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

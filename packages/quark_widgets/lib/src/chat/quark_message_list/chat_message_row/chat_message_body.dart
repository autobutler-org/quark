import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../../theme/quark_tokens.dart';
import '../../chat_links.dart';
import '../../chat_mentions.dart';

/// The text of a chat message, with the web addresses in it drawn as links.
///
/// With [onOpenLink] set, each `http://`, `https://` or `www.` address in
/// [text] takes the theme's primary color and an underline, and a tap fires
/// [onOpenLink] with its [Uri]; the caller opens it. The text itself is drawn
/// exactly as written, as plain spans, so a long address still wraps and
/// nothing in a message is interpreted. With [onOpenLink] null the text is
/// plain: no link is styled that a tap could not open.
///
/// Each `@name` in [text] that names one of [mentionNames] is drawn as a
/// mention (see [ChatMentions]), and more heavily when it reaches
/// [selfName], the reader: names them, or is `@everyone`. A mention is not tappable, and one inside a web address stays
/// part of the link.
///
/// A part of `ChatMessageRow`, tested through `QuarkMessageList`. Spans carry
/// no keys, so a test or a script reaches a link by its text inside the key
/// the row puts on this widget.
class ChatMessageBody extends StatefulWidget {
  /// Creates the body [text] of a message.
  const ChatMessageBody({
    required this.text,
    this.style,
    this.onOpenLink,
    this.mentionNames = const [],
    this.selfName,
    super.key,
  });

  /// The message text, drawn as written.
  final String text;

  /// The style of the text that is not a link, and the base of a link's.
  final TextStyle? style;

  /// Called with a link's address when it is tapped. Null draws [text] with
  /// no links.
  final ValueChanged<Uri>? onOpenLink;

  /// The names an `@mention` in [text] can resolve to. Empty draws none.
  final List<String> mentionNames;

  /// The reader's own name, whose mentions stand out from the rest. Null
  /// draws every mention alike.
  final String? selfName;

  /// The web addresses in [text], in order, by the rules of
  /// [ChatLinks.linksIn].
  static List<ChatMessageLink> linksIn(String text) => ChatLinks.linksIn(text);

  @override
  State<ChatMessageBody> createState() => _ChatMessageBodyState();
}

class _ChatMessageBodyState extends State<ChatMessageBody> {
  List<ChatMessageLink> _links = const [];
  List<TapGestureRecognizer> _recognizers = const [];

  @override
  void initState() {
    super.initState();
    _findLinks();
  }

  @override
  void didUpdateWidget(ChatMessageBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        (oldWidget.onOpenLink == null) != (widget.onOpenLink == null)) {
      _disposeRecognizers();
      _findLinks();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _findLinks() {
    _links = widget.onOpenLink == null
        ? const []
        : ChatMessageBody.linksIn(widget.text);
    // Each recognizer reads the callback when tapped, so a parent that hands
    // down a new closure every build does not cost a recognizer mid-tap.
    _recognizers = [
      for (final link in _links)
        TapGestureRecognizer()..onTap = () => widget.onOpenLink?.call(link.uri),
    ];
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final mentions = [
      for (final mention in ChatMentions.mentionsIn(text, widget.mentionNames))
        if (!_links.any((l) => mention.start < l.end && l.start < mention.end))
          mention,
    ];
    if (_links.isEmpty && mentions.isEmpty) {
      return Text(text, style: widget.style);
    }

    final tokens = QuarkTokens.of(context);
    final primary = tokens.primary;
    final selfName = widget.selfName;
    final linkStyle = TextStyle(
      color: primary,
      decoration: TextDecoration.underline,
      decorationColor: primary,
    );
    final marks = <({int start, int end, InlineSpan span})>[
      for (final (index, link) in _links.indexed)
        (
          start: link.start,
          end: link.end,
          span: TextSpan(
            text: text.substring(link.start, link.end),
            style: linkStyle,
            mouseCursor: SystemMouseCursors.click,
            recognizer: _recognizers[index],
          ),
        ),
      for (final mention in mentions)
        (
          start: mention.start,
          end: mention.end,
          span: TextSpan(
            text: text.substring(mention.start, mention.end),
            style: ChatMentions.styleOf(
              tokens,
              isSelf:
                  selfName != null &&
                  ChatMentions.reaches(mention.name, selfName),
            ),
          ),
        ),
    ]..sort((a, b) => a.start.compareTo(b.start));
    final spans = <InlineSpan>[];
    var at = 0;
    for (final mark in marks) {
      if (mark.start > at) {
        spans.add(TextSpan(text: text.substring(at, mark.start)));
      }
      spans.add(mark.span);
      at = mark.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));

    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}

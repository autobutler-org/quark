import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../../../core/copy_button.dart';
import '../../../markdown/quark_markdown_view/markdown_block.dart';
import '../../../markdown/quark_markdown_view/markdown_code_block.dart';
import '../../../markdown/quark_markdown_view/markdown_inline_spans.dart';
import '../../../theme/quark_tokens.dart';
import '../../chat_emoji.dart';
import '../../chat_links.dart';
import '../../chat_markdown.dart';
import '../../chat_mentions.dart';
import 'chat_message_body/chat_inline_emoji.dart';

/// The text of a chat message, formatted by the rules of [ChatMarkdown]
/// (#4408): bold, italic, strikethrough, code, fenced code blocks, quotes,
/// lists and `[label](address)` links. A message made only of 1–3 emoji
/// (ignoring whitespace) renders at [ChatEmojis.bigEmojiScale] text size
/// (#4409). Headings, tables, raw HTML and images are drawn as the text
/// that was typed, and nothing in a message makes this fetch anything. A line
/// break is a line break.
///
/// A code block keeps its spacing in a monospace panel that scrolls sideways,
/// so a long line never widens the message. With [onCopyCode] set it has a
/// copy button, which hands [onCopyCode] the block's code and nothing else;
/// the caller puts it on the clipboard.
///
/// With [onOpenLink] set, each `http://`, `https://` or `www.` address in
/// running text, and each written link whose address [ChatMarkdown] allows,
/// takes the theme's primary color and an underline, and a tap fires
/// [onOpenLink] with its [Uri]; the caller opens it. Links are text spans, so
/// a long address still wraps. With [onOpenLink] null nothing is a link: a
/// written link shows its label, and no link is styled that a tap could not
/// open.
///
/// Each `@name` in [text] that names one of [mentionNames] is drawn as a
/// mention (see [ChatMentions]), and more heavily when it reaches
/// [selfName], the reader: names them, or is `@everyone`. One of a member with
/// a nickname in [mentionLabels] reads `@nickname` (#5386). A mention is not
/// tappable. Neither mentions nor addresses are found inside code, and one
/// inside a link stays part of the link.
///
/// Each `:name:` in [text] that names one of [householdEmoji] (#5366) is drawn
/// as its picture at the height of the text, by the same rule: not inside
/// code or a link. It counts as an emoji for the big size, is read out by its
/// name, and copies as the text typed (see `ChatInlineEmoji`). Any other
/// `:name:` stays text.
///
/// A part of `ChatMessageRow`, tested through `QuarkMessageList` and its own
/// test. Spans carry no keys, so a test or a script reaches a link by its
/// text inside the key the row puts on this widget.
///
/// Key prefixes: `chat_code_copy_<n>` on the copy button of the `<n>`th code
/// block, counting from 0 (a block with the same code as an earlier one
/// shares that one's number).
///
/// ```dart
/// ChatMessageBody(
///   text: 'Run **this**:\n```\nmake check\n```',
///   onOpenLink: launch,
///   onCopyCode: copy,
/// );
/// ```
class ChatMessageBody extends StatefulWidget {
  /// Creates the body [text] of a message.
  const ChatMessageBody({
    required this.text,
    this.style,
    this.onOpenLink,
    this.onCopyCode,
    this.mentionNames = const [],
    this.mentionLabels = const {},
    this.selfName,
    this.householdEmoji = const {},
    super.key,
  });

  /// The message text, its Markdown source as typed.
  final String text;

  /// The style of the text that is not a link, and the base of a link's.
  final TextStyle? style;

  /// Called with a link's address when it is tapped. Null draws [text] with
  /// no links.
  final ValueChanged<Uri>? onOpenLink;

  /// Called with a code block's code when its copy button is pressed. Null
  /// leaves the button out.
  final Future<void> Function(String code)? onCopyCode;

  /// The names an `@mention` in [text] can resolve to. Empty draws none.
  final List<String> mentionNames;

  /// The nickname drawn for each of [mentionNames] that has one.
  final Map<String, String> mentionLabels;

  /// The reader's own name, whose mentions stand out from the rest. Null
  /// draws every mention alike.
  final String? selfName;

  /// The household's own emoji by name, each with its picture already on this
  /// device: drawing one must not fetch it.
  final Map<String, ImageProvider> householdEmoji;

  /// The web addresses in [text], in order, by the rules of
  /// [ChatLinks.linksIn].
  static List<ChatMessageLink> linksIn(String text) => ChatLinks.linksIn(text);

  @override
  State<ChatMessageBody> createState() => _ChatMessageBodyState();
}

class _ChatMessageBodyState extends State<ChatMessageBody> {
  List<md.Node> _blocks = const [];
  List<String> _codes = const [];
  List<TapGestureRecognizer> _recognizers = const [];

  @override
  void initState() {
    super.initState();
    _parse();
  }

  @override
  void didUpdateWidget(ChatMessageBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        (oldWidget.onOpenLink == null) != (widget.onOpenLink == null) ||
        !listEquals(oldWidget.mentionNames, widget.mentionNames) ||
        !setEquals(
          oldWidget.householdEmoji.keys.toSet(),
          widget.householdEmoji.keys.toSet(),
        )) {
      _disposeRecognizers();
      _parse();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  /// Whether the message is one to three emoji and nothing else.
  bool get _isBigEmoji => ChatEmojis.isBigEmojiOnly(
    widget.text,
    household: widget.householdEmoji.keys,
  );

  void _parse() {
    if (_isBigEmoji) {
      _blocks = const [];
      _codes = const [];
      _recognizers = const [];
      return;
    }
    _blocks = ChatMarkdown.parse(
      widget.text,
      findLinks: widget.onOpenLink != null,
      mentionNames: widget.mentionNames,
      household: widget.householdEmoji.keys,
    );
    final links = <int, Uri>{};
    final codes = <String>[];
    void walk(md.Node node) {
      if (node is! md.Element) return;
      if (node.tag == ChatMarkdown.linkTag) {
        links[int.parse(node.attributes[ChatMarkdown.linkIndexAttribute]!)] =
            Uri.parse(node.attributes[ChatMarkdown.hrefAttribute]!);
      } else if (node.tag == 'pre') {
        codes.add(markdownCodeText(node));
      }
      node.children?.forEach(walk);
    }

    _blocks.forEach(walk);
    _codes = codes;
    // Each recognizer reads the callback when tapped, so a parent that hands
    // down a new closure every build does not cost a recognizer mid-tap.
    _recognizers = [
      for (var index = 0; index < links.length; index++)
        TapGestureRecognizer()
          ..onTap = () => widget.onOpenLink?.call(links[index]!),
    ];
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
  }

  /// [span] and every span under it firing [recognizer] when tapped: a tap
  /// lands on the innermost span, so each one has to carry it.
  static InlineSpan _tappable(
    InlineSpan span,
    TapGestureRecognizer recognizer,
  ) => span is TextSpan
      ? TextSpan(
          text: span.text,
          style: span.style,
          semanticsLabel: span.semanticsLabel,
          mouseCursor: SystemMouseCursors.click,
          recognizer: recognizer,
          children: [
            for (final child in span.children ?? const <InlineSpan>[])
              _tappable(child, recognizer),
          ],
        )
      : span;

  /// The picture of household emoji [name] in text drawn in [style], standing
  /// for the [text] typed.
  InlineSpan _emoji(String name, String text, TextStyle style) => WidgetSpan(
    alignment: PlaceholderAlignment.middle,
    style: style,
    child: ChatInlineEmoji(
      name: name,
      text: text,
      image: widget.householdEmoji[name]!,
      size: (style.fontSize ?? 14) * ChatInlineEmoji.scale,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    if (_isBigEmoji) {
      final text = widget.text.trim();
      final big = style.copyWith(
        fontSize: (style.fontSize ?? 14) * ChatEmojis.bigEmojiScale,
        height: 1.2,
      );
      final pictures = ChatEmojis.householdIn(text, widget.householdEmoji.keys);
      if (pictures.isEmpty) return Text(text, style: big);
      var at = 0;
      return Text.rich(
        TextSpan(
          style: big,
          children: [
            for (final (:start, :end, :name) in pictures) ...[
              TextSpan(text: text.substring(at, start)),
              _emoji(name, text.substring(start, at = end), big),
            ],
            TextSpan(text: text.substring(at)),
          ],
        ),
      );
    }
    final selfName = widget.selfName;
    final primary = tokens.primary;
    final linkStyle = TextStyle(
      color: primary,
      decoration: TextDecoration.underline,
      decorationColor: primary,
    );

    List<InlineSpan>? spans(
      md.Element element,
      TextStyle style,
      List<InlineSpan> Function(TextStyle style) children,
    ) => switch (element.tag) {
      ChatMarkdown.mentionTag => [
        TextSpan(
          text: switch (widget.mentionLabels[element.attributes[ChatMarkdown
              .nameAttribute]]) {
            null => element.textContent,
            final label => '@$label',
          },
          style: style.merge(
            ChatMentions.styleOf(
              tokens,
              isSelf:
                  selfName != null &&
                  ChatMentions.reaches(
                    element.attributes[ChatMarkdown.nameAttribute]!,
                    selfName,
                  ),
            ),
          ),
        ),
      ],
      ChatMarkdown.linkTag => [
        for (final span in children(style.merge(linkStyle)))
          _tappable(
            span,
            _recognizers[int.parse(
              element.attributes[ChatMarkdown.linkIndexAttribute]!,
            )],
          ),
      ],
      ChatMarkdown.emojiTag => [
        _emoji(
          element.attributes[ChatMarkdown.nameAttribute]!,
          element.textContent,
          style,
        ),
      ],
      _ => null,
    };

    final blocks = _blocks;
    if (blocks.isEmpty) return Text(widget.text, style: widget.style);
    final only = blocks.singleOrNull;
    if (only is md.Element && only.tag == 'p') {
      final children = only.children ?? const <md.Node>[];
      // Nothing formatted: plain text, as cheap as it was before Markdown.
      if (children.every(
        (node) => node is md.Text || (node is md.Element && node.tag == 'br'),
      )) {
        return Text(
          children.map((node) => node is md.Text ? node.text : '\n').join(),
          style: widget.style,
        );
      }
      return Text.rich(
        TextSpan(
          style: widget.style,
          children: markdownInlineSpans(
            children,
            style: style,
            quark: tokens,
            spanBuilder: spans,
          ),
        ),
      );
    }

    final onCopyCode = widget.onCopyCode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        for (final block in blocks)
          MarkdownBlock(
            node: block,
            style: style,
            spanBuilder: spans,
            codeBlockBuilder: onCopyCode == null
                ? null
                : (context, language, code, fallback) => Stack(
                    fit: StackFit.passthrough,
                    children: [
                      // As tall as the button, so a one-line block holds it.
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          minHeight: kMinInteractiveDimension,
                        ),
                        child: fallback,
                      ),
                      PositionedDirectional(
                        top: 0,
                        end: 0,
                        child: KeyedSubtree(
                          key: ValueKey(
                            'chat_code_copy_${_codes.indexOf(code)}',
                          ),
                          child: CopyButton(text: code, onCopy: onCopyCode),
                        ),
                      ),
                    ],
                  ),
          ),
      ],
    );
  }
}

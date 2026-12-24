import 'package:markdown/markdown.dart' as md;

import 'chat_emoji.dart';
import 'chat_links.dart';
import 'chat_mentions.dart';

/// How chat reads Markdown in a message (#4408), shared by the message list,
/// which draws it, and the app, which searches and quotes it.
///
/// Chat is end-to-end encrypted, so the source as typed is what travels and
/// what is stored; each reader formats it. Only a short list of syntax is
/// read: `**bold**`, `*italic*` and `_italic_`, `~~strikethrough~~`,
/// `` `code` ``, fenced code blocks, `>` quotes, bulleted and numbered
/// lists, `[label](address)` links and backslash escapes. Everything else,
/// headings, tables, rules, raw HTML and images among them, stays the text
/// that was typed. An image is never an image: nothing a message says makes a
/// reader's device fetch anything.
///
/// A link's address has to be one of [linkSchemes] with a host, or a bare
/// `www.` address, which opens as `https://`, the same rule as the addresses
/// [ChatLinks] finds in running text. A link to anything else (`javascript:`,
/// `file:`, a relative path) stays the text that was typed.
///
/// A line break in a paragraph is a line break, as people expect of chat.
abstract final class ChatMarkdown {
  /// The schemes a `[label](address)` link may open.
  static const Set<String> linkSchemes = {'http', 'https'};

  /// The tag of a link, written or found, in the tree [parse] returns. Its
  /// [hrefAttribute] is the address it opens, and its [linkIndexAttribute]
  /// its 0-based position among the message's links.
  static const String linkTag = 'chat-link';

  /// The tag of a mention in the tree [parse] returns. Its [nameAttribute]
  /// is the member it names, spelled as the member list spells it.
  static const String mentionTag = 'chat-mention';

  /// The tag of a household emoji (#5366) in the tree [parse] returns. Its
  /// [nameAttribute] is the emoji's name, and its text the `:name:` typed.
  static const String emojiTag = 'chat-emoji';

  /// The attribute holding a [linkTag]'s address.
  static const String hrefAttribute = 'href';

  /// The attribute holding a [linkTag]'s position among the links.
  static const String linkIndexAttribute = 'data-chat-link';

  /// The attribute holding the name a [mentionTag] or an [emojiTag] names.
  static const String nameAttribute = 'data-name';

  static const Set<String> _verbatim = {'code', 'pre'};

  static const Set<String> _blockTags = {
    'p',
    'pre',
    'blockquote',
    'ul',
    'ol',
    'li',
  };

  /// Parses [text] into blocks: `p`, `pre`, `blockquote`, `ul` and `ol`
  /// elements, each holding text, `strong`, `em`, `del`, `code` and `br`,
  /// and [linkTag], [mentionTag] and [emojiTag] elements.
  ///
  /// With [findLinks], each web address in running text is a [linkTag], as
  /// [ChatLinks.linksIn] finds them, and so is each written link; without, a
  /// written link is its label and nothing else is a link. Each `@name` that
  /// names one of [mentionNames], by the rules of [ChatMentions.mentionsIn],
  /// is a [mentionTag], and each `:name:` of a [household] emoji, by those of
  /// [ChatEmojis.householdIn], an [emojiTag]. None is found inside code or
  /// inside a link.
  static List<md.Node> parse(
    String text, {
    bool findLinks = true,
    List<String> mentionNames = const [],
    Iterable<String> household = const [],
  }) {
    final blocks = md.Document(
      withDefaultBlockSyntaxes: false,
      withDefaultInlineSyntaxes: false,
      encodeHtml: false,
      blockSyntaxes: const [
        md.EmptyBlockSyntax(),
        md.FencedCodeBlockSyntax(),
        md.BlockquoteSyntax(),
        md.UnorderedListSyntax(),
        md.OrderedListSyntax(),
        md.ParagraphSyntax(),
      ],
      inlineSyntaxes: [
        // `![` is text, so its bracket never opens a link and an image's
        // source reads as typed.
        md.TextSyntax(r'!\[', startCharacter: 0x21),
        md.EscapeSyntax(),
        // Text too, so the underscores of `:_our_dog_:` are not emphasis.
        if (household.isNotEmpty)
          md.TextSyntax(
            ':(?:${household.map(RegExp.escape).join('|')}):',
            startCharacter: 0x3A,
          ),
        md.EmphasisSyntax.asterisk(),
        md.EmphasisSyntax.underscore(),
        md.StrikethroughSyntax(),
        md.CodeSyntax(),
        md.LinkSyntax(),
      ],
    ).parse(text);
    var links = 0;

    List<md.Node> inText(String text) {
      final found = findLinks ? ChatLinks.linksIn(text) : const [];
      final mentions = [
        for (final mention in ChatMentions.mentionsIn(text, mentionNames))
          if (!found.any((l) => mention.start < l.end && l.start < mention.end))
            mention,
      ];
      final emoji = [
        for (final range in ChatEmojis.householdIn(text, household))
          if (![
            for (final link in found) (start: link.start, end: link.end),
            for (final m in mentions) (start: m.start, end: m.end),
          ].any((o) => range.start < o.end && o.start < range.end))
            range,
      ];
      final marks = <({int start, int end, md.Node node})>[
        for (final link in found)
          (
            start: link.start,
            end: link.end,
            node: md.Element(linkTag, [
              md.Text(text.substring(link.start, link.end)),
            ])..attributes[hrefAttribute] = link.uri.toString(),
          ),
        for (final mention in mentions)
          (
            start: mention.start,
            end: mention.end,
            node: md.Element(mentionTag, [
              md.Text(text.substring(mention.start, mention.end)),
            ])..attributes[nameAttribute] = mention.name,
          ),
        for (final range in emoji)
          (
            start: range.start,
            end: range.end,
            node: md.Element(emojiTag, [
              md.Text(text.substring(range.start, range.end)),
            ])..attributes[nameAttribute] = range.name,
          ),
      ]..sort((a, b) => a.start.compareTo(b.start));
      final out = <md.Node>[];
      var at = 0;
      void plain(String part) {
        for (final (index, line) in part.split('\n').indexed) {
          if (index > 0) out.add(md.Element.empty('br'));
          if (line.isNotEmpty) out.add(md.Text(line));
        }
      }

      for (final mark in marks) {
        plain(text.substring(at, mark.start));
        final node = mark.node;
        if (node is md.Element && node.tag == linkTag) {
          node.attributes[linkIndexAttribute] = '${links++}';
        }
        out.add(node);
        at = mark.end;
      }
      plain(text.substring(at));
      return out;
    }

    List<md.Node> visit(md.Node node) {
      if (node is md.Text) return inText(node.text);
      if (node is! md.Element) return [node];
      if (_verbatim.contains(node.tag)) return [node];
      if (node.tag == 'a') {
        final href = node.attributes['href'] ?? '';
        final uri = linkTarget(href);
        // Inside a link nothing is a link, a mention or an emoji.
        final children = [
          for (final child in _merged(node.children ?? const []))
            ..._label(child),
        ];
        if (uri == null) {
          return [md.Text('['), ...children, md.Text(']($href)')];
        }
        if (!findLinks) return children;
        return [
          md.Element(linkTag, children)
            ..attributes[hrefAttribute] = uri.toString()
            ..attributes[linkIndexAttribute] = '${links++}',
        ];
      }
      final children = node.children;
      if (children == null) return [node];
      final copy = md.Element(node.tag, [
        for (final child in _merged(children)) ...visit(child),
      ]);
      copy.attributes.addAll(node.attributes);
      return [copy];
    }

    return [for (final block in _merged(blocks)) ...visit(block)];
  }

  /// [nodes] with each run of text nodes joined into one, as the parser
  /// does not always leave them, so an `@` and the name after it are read
  /// together.
  static List<md.Node> _merged(List<md.Node> nodes) {
    final out = <md.Node>[];
    for (final node in nodes) {
      final last = out.lastOrNull;
      if (node is md.Text && last is md.Text) {
        out.last = md.Text(last.text + node.text);
      } else {
        out.add(node);
      }
    }
    return out;
  }

  /// [node] inside a link's label: its emphasis kept, nothing in it a link
  /// or a mention.
  static List<md.Node> _label(md.Node node) {
    if (node is! md.Element || node.children == null) return [node];
    final copy = md.Element(node.tag, [
      for (final child in _merged(node.children!)) ..._label(child),
    ]);
    copy.attributes.addAll(node.attributes);
    return [copy];
  }

  /// The address a link written to [href] opens, or null when it may not
  /// be one: not one of [linkSchemes], or no host. A bare `www.` address
  /// opens as `https://`.
  static Uri? linkTarget(String href) {
    final bare = href.toLowerCase().startsWith('www.');
    final uri = Uri.tryParse(bare ? 'https://$href' : href);
    if (uri == null ||
        !linkSchemes.contains(uri.scheme.toLowerCase()) ||
        uri.host.isEmpty) {
      return null;
    }
    return uri;
  }

  /// [text] as a reader sees it once formatted, without the markup: the
  /// text on-device search matches. Blocks and list items each start a line.
  static String plainText(String text) {
    final out = StringBuffer();
    void write(md.Node node) {
      if (node is! md.Element) return out.write(node.textContent);
      final isBlock = _blockTags.contains(node.tag);
      if (isBlock && out.isNotEmpty && !out.toString().endsWith('\n')) {
        out.write('\n');
      }
      if (node.tag == 'br') return out.write('\n');
      if (node.tag == 'pre') return out.write(node.textContent);
      node.children?.forEach(write);
    }

    parse(text, findLinks: false).forEach(write);
    return out.toString().trimRight();
  }

  /// [text] without its markup on one line, every run of white space one
  /// space: what a reply's quote and other short previews show.
  static String oneLine(String text) =>
      plainText(text).replaceAll(RegExp(r'\s+'), ' ').trim();
}

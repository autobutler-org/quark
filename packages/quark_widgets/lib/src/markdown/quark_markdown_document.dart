import 'package:markdown/markdown.dart' as md;

/// The attribute [QuarkMarkdownDocument.parse] writes on every link, image,
/// task checkbox and alert: its 0-based position among elements of its kind,
/// in document order. `QuarkMarkdownView` builds its keys from it.
const String markdownIndexAttribute = 'data-quark-index';

/// The kind of GitHub alert [element] is (`note`, `tip`, `important`,
/// `warning` or `caution`), or null when it is not one.
String? markdownAlertKind(md.Element element) {
  if (element.tag != 'div') return null;
  final classes = (element.attributes['class'] ?? '').split(' ');
  if (!classes.contains('markdown-alert')) return null;
  const prefix = 'markdown-alert-';
  return classes
      .firstWhere((name) => name.startsWith(prefix), orElse: () => prefix)
      .substring(prefix.length);
}

/// Immutable parsed Markdown, the input of `QuarkMarkdownView`.
///
/// Parsing a large file is not free, so the caller parses once, in a
/// controller, and hands the result to the view; nothing is parsed in `build`.
/// The source is read as GitHub Flavored Markdown (tables, task lists,
/// strikethrough, bare links, alerts). Raw HTML is never turned into elements: it stays
/// in the tree as the text it was written as.
///
/// ```dart
/// final document = QuarkMarkdownDocument.parse('# Notes\n\nHello *there*.');
/// ```
class QuarkMarkdownDocument {
  /// A document with nothing in it, for the time before a file has loaded.
  const QuarkMarkdownDocument.empty()
    : blocks = const [],
      words = 0,
      characters = 0;

  QuarkMarkdownDocument._(
    this.blocks, {
    required this.words,
    required this.characters,
  });

  /// Parses [source] as GitHub Flavored Markdown.
  factory QuarkMarkdownDocument.parse(String source) {
    final blocks = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      // Alerts are GitHub's, not GFM's: the package only puts them in its
      // gitHubWeb set, which also brings header ids and emoji.
      blockSyntaxes: const [md.AlertBlockSyntax()],
      encodeHtml: false,
    ).parse(source);
    final counts = <String, int>{};
    void number(md.Node node) {
      if (node is! md.Element) return;
      final kind = const {'a', 'img', 'input'}.contains(node.tag)
          ? node.tag
          : markdownAlertKind(node) != null
          ? 'alert'
          : null;
      if (kind != null) {
        final index = counts[kind] ?? 0;
        node.attributes[markdownIndexAttribute] = '$index';
        counts[kind] = index + 1;
      }
      node.children?.forEach(number);
    }

    blocks.forEach(number);
    final textCounts = _countMarkdownText(blocks);
    return QuarkMarkdownDocument._(
      List.unmodifiable(blocks),
      words: textCounts.words,
      characters: textCounts.characters,
    );
  }

  /// The top-level block nodes, in source order: `md.Element`s for headings,
  /// paragraphs, lists and the rest, and an `md.Text` for a block of raw HTML.
  final List<md.Node> blocks;

  /// The words counted from the parsed document's visible text.
  final int words;

  /// The non-line-break characters counted from the parsed document's visible
  /// text.
  final int characters;

  /// Whether the source held no content at all.
  bool get isEmpty => blocks.isEmpty;
}

final RegExp _nonWhitespace = RegExp(r'\S+');

const _markdownBlockTags = {
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'li',
  'td',
  'th',
  'pre',
  'blockquote',
  'div',
  'tr',
  'ul',
  'ol',
  'table',
  'hr',
  'br',
};

({int words, int characters}) _countMarkdownText(List<md.Node> blocks) {
  var words = 0;
  var characters = 0;
  final segment = StringBuffer();

  void flush() {
    if (segment.isEmpty) return;
    final text = segment.toString();
    segment.clear();
    words += _nonWhitespace.allMatches(text).length;
    for (final rune in text.runes) {
      if (rune != 0x0A && rune != 0x0D) characters++;
    }
  }

  void walk(md.Node node) {
    if (node is md.Text) {
      segment.write(node.text);
      return;
    }
    if (node is! md.Element) return;
    final isBoundary = _markdownBlockTags.contains(node.tag);
    if (isBoundary) flush();
    node.children?.forEach(walk);
    if (isBoundary) flush();
  }

  for (final block in blocks) {
    walk(block);
    flush();
  }
  return (words: words, characters: characters);
}

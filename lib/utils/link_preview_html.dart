// cspell:ignore noscript ndash mdash hellip lsquo rsquo ldquo rdquo middot
/// What a link preview reads from a page (#4637): its `<title>` and its Open
/// Graph tags, nothing else.
typedef LinkPreviewTags = ({
  String? title,
  String? siteName,
  String? description,
  String? image,
});

/// Reads the title and Open Graph tags out of the start of an HTML page.
///
/// This is text matching, not a browser: nothing is run, no stylesheet or
/// script is loaded, and `<script>`, `<style>`, `<noscript>` and comments
/// are cut out first, so a tag written inside one is not read. Only the head
/// is read, up to `</head>` or the end of [html]. `og:title` wins over the
/// `<title>`; `og:site_name`, `og:description` and `og:image` (or
/// `og:image:secure_url` / `og:image:url`) are read as written. Entities are
/// decoded; nothing here is trimmed to length, which is the caller's job.
LinkPreviewTags readLinkPreviewTags(String html) {
  final headEnd = _headEnd.firstMatch(html)?.start;
  var head = headEnd == null ? html : html.substring(0, headEnd);
  head = head.replaceAll(_hidden, ' ');
  // One left open, cut off by the byte limit, hides the rest of the head.
  final unclosed = _hiddenOpen.firstMatch(head)?.start;
  if (unclosed != null) head = head.substring(0, unclosed);

  final meta = <String, String>{};
  for (final tag in _metaTag.allMatches(head)) {
    final attributes = <String, String>{};
    for (final attribute in _attribute.allMatches(tag.group(1)!)) {
      attributes[attribute.group(1)!.toLowerCase()] =
          attribute.group(2) ?? attribute.group(3) ?? attribute.group(4) ?? '';
    }
    final name = (attributes['property'] ?? attributes['name'])?.toLowerCase();
    final content = attributes['content'];
    if (name == null || content == null || !name.startsWith('og:')) continue;
    meta.putIfAbsent(name, () => _decodeEntities(content));
  }

  final title = _titleTag.firstMatch(head)?.group(1);
  String? nonEmpty(String? value) =>
      value == null || value.trim().isEmpty ? null : value;
  return (
    title:
        nonEmpty(meta['og:title']) ??
        nonEmpty(title == null ? null : _decodeEntities(title)),
    siteName: nonEmpty(meta['og:site_name']),
    description: nonEmpty(meta['og:description']),
    image: nonEmpty(
      meta['og:image:secure_url'] ?? meta['og:image'] ?? meta['og:image:url'],
    ),
  );
}

final RegExp _headEnd = RegExp(r'</head\s*>|<body[\s>]', caseSensitive: false);

/// Elements whose content is never page text, and comments.
final RegExp _hidden = RegExp(
  r'<!--.*?-->|<(script|style|noscript|template)\b[^>]*>.*?</\1\s*>',
  caseSensitive: false,
  dotAll: true,
);

final RegExp _hiddenOpen = RegExp(
  r'<!--|<(script|style|noscript|template)\b',
  caseSensitive: false,
);

final RegExp _metaTag = RegExp(
  r'<meta\b([^>]*)>',
  caseSensitive: false,
  dotAll: true,
);

final RegExp _attribute = RegExp(
  r'''([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))''',
  dotAll: true,
);

final RegExp _titleTag = RegExp(
  r'<title\b[^>]*>(.*?)</title\s*>',
  caseSensitive: false,
  dotAll: true,
);

final RegExp _entity = RegExp(
  r'&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]+);',
);

const Map<String, String> _namedEntities = {
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'ndash': '–',
  'mdash': '—',
  'hellip': '…',
  'lsquo': '‘',
  'rsquo': '’',
  'ldquo': '“',
  'rdquo': '”',
  'middot': '·',
  'copy': '©',
  'reg': '®',
  'trade': '™',
};

/// [text] with its character references decoded. One that is unknown, or
/// names no valid code point, is left as written.
String _decodeEntities(String text) => text.replaceAllMapped(_entity, (m) {
  final body = m.group(1)!;
  if (!body.startsWith('#')) return _namedEntities[body] ?? m.group(0)!;
  final hex = body.length > 1 && (body[1] == 'x' || body[1] == 'X');
  final code = int.tryParse(
    hex ? body.substring(2) : body.substring(1),
    radix: hex ? 16 : 10,
  );
  if (code == null ||
      code <= 0 ||
      code > 0x10ffff ||
      (code >= 0xd800 && code <= 0xdfff)) {
    return m.group(0)!;
  }
  return String.fromCharCode(code);
});

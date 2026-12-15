/// Pure-Dart parser for sanitized feed entry HTML produced by
/// `internal/feeds/sanitize.go` (#3716).
///
/// The backend already strips active content and rewrites `<img src>` to
/// `<img data-quark-image="<key>">` before persisting entries. This parser
/// enforces a second defense-in-depth layer in the client: dangerous subtrees
/// (`script`, `style`, `iframe`, `svg`, `form`, etc.) are dropped, raw `src`
/// and `srcset` attributes on `<img>` are ignored, and `<a href>` values are
/// validated to allow only `http`, `https`, and `mailto` URIs.
library;

/// A node in a parsed sanitized feed article tree.
sealed class FeedHtmlNode {
  /// Base constructor for HTML AST nodes.
  const FeedHtmlNode();
}

/// Plain text inside an article tree.
final class FeedHtmlText extends FeedHtmlNode {
  /// Creates a text node holding decoded [text].
  const FeedHtmlText(this.text);

  /// Decoded text content.
  final String text;
}

/// An allowlisted HTML element with sanitized [attributes] and [children].
final class FeedHtmlElement extends FeedHtmlNode {
  /// Creates an element node for lowercase [tag].
  const FeedHtmlElement({
    required this.tag,
    this.attributes = const {},
    this.children = const [],
  });

  /// Lowercase HTML tag name (e.g. `p`, `h2`, `a`, `img`, `table`).
  final String tag;

  /// Sanitized attribute map.
  final Map<String, String> attributes;

  /// Child nodes in document order.
  final List<FeedHtmlNode> children;
}

const int _maxHtmlParseDepth = 64;

const Set<String> _droppedSubtreeTags = {
  'applet',
  'base',
  'button',
  'embed',
  'form',
  'head',
  'iframe',
  'input',
  'link',
  'math',
  'meta',
  'noscript',
  'object',
  'script',
  'select',
  'style',
  'svg',
  'template',
  'textarea',
  'title',
};

const Set<String> _voidTags = {'br', 'hr', 'img'};

final RegExp _invalidKeyChars = RegExp(r'[\s/\\\x00-\x1f\x7f]');

/// Validates and parses an external link URL allowed in feed articles
/// (`http`, `https`, or `mailto` only). Returns null for unsafe or malformed
/// URIs such as `javascript:`, `data:`, `file:`, or empty strings.
Uri? safeFeedLinkUri(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      trimmed.startsWith('#') ||
      trimmed.length > 4096 ||
      trimmed.contains('\\')) {
    return null;
  }
  for (final code in trimmed.codeUnits) {
    if (code < 0x20 || code == 0x7f) return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  return switch (scheme) {
    'http' || 'https' when uri.host.isNotEmpty => uri,
    'mailto' when uri.path.trim().isNotEmpty => uri,
    _ => null,
  };
}

/// Validates a `data-quark-image` proxy key so malformed or path-traversal
/// values are never sent to Quark's image proxy endpoint.
String? safeFeedImageKey(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      trimmed.length > 128 ||
      trimmed.contains('..') ||
      _invalidKeyChars.hasMatch(trimmed)) {
    return null;
  }
  return trimmed;
}

/// Parses sanitized HTML [source] into a tree of [FeedHtmlNode]s.
List<FeedHtmlNode> parseSanitizedFeedHtml(String source) {
  if (source.trim().isEmpty) return const [];
  final parser = _FeedHtmlParser(source);
  return parser.parse();
}

class _FeedHtmlParser {
  _FeedHtmlParser(this.input);

  final String input;
  int pos = 0;

  List<FeedHtmlNode> parse() => _parseChildren(null, 0);

  List<FeedHtmlNode> _parseChildren(String? endTag, int depth) {
    final nodes = <FeedHtmlNode>[];
    while (pos < input.length) {
      final lt = input.indexOf('<', pos);
      if (lt < 0) {
        _appendText(nodes, input.substring(pos));
        pos = input.length;
        break;
      }
      if (lt > pos) {
        _appendText(nodes, input.substring(pos, lt));
        pos = lt;
      }

      if (input.startsWith('<!--', pos)) {
        final close = input.indexOf('-->', pos + 4);
        pos = close < 0 ? input.length : close + 3;
        continue;
      }
      if (input.startsWith('<!', pos) || input.startsWith('<?', pos)) {
        final close = input.indexOf('>', pos + 2);
        pos = close < 0 ? input.length : close + 1;
        continue;
      }
      if (input.startsWith('</', pos)) {
        final closing = _readClosingTag();
        if (closing == null) {
          _appendText(nodes, '<');
          pos++;
          continue;
        }
        if (endTag != null && closing == endTag) {
          return nodes;
        }
        // Ignore unmatched closing tags gracefully.
        continue;
      }

      final startTag = _readOpeningTag();
      if (startTag == null) {
        _appendText(nodes, '<');
        pos++;
        continue;
      }

      final tag = startTag.tag;
      if (_droppedSubtreeTags.contains(tag)) {
        if (!startTag.selfClosing && !_voidTags.contains(tag)) {
          _skipUntilClosing(tag);
        }
        continue;
      }

      if (_voidTags.contains(tag) || startTag.selfClosing) {
        final built = _buildElement(tag, startTag.attrs, const []);
        if (built != null) nodes.add(built);
        continue;
      }

      if (depth >= _maxHtmlParseDepth) {
        _skipUntilClosing(tag);
        continue;
      }

      final children = _parseChildren(tag, depth + 1);
      final built = _buildElement(tag, startTag.attrs, children);
      if (built != null) {
        nodes.add(built);
      } else {
        // For stripped/invalid anchors (e.g. missing or unsafe href), keep text.
        nodes.addAll(children);
      }
    }
    return nodes;
  }

  FeedHtmlNode? _buildElement(
    String tag,
    Map<String, String> rawAttrs,
    List<FeedHtmlNode> children,
  ) {
    if (tag == 'img') {
      final key = safeFeedImageKey(rawAttrs['data-quark-image']);
      if (key == null) {
        return null;
      }
      final attrs = <String, String>{'data-quark-image': key};
      for (final name in const ['alt', 'title', 'width', 'height']) {
        final val = rawAttrs[name];
        if (val != null) attrs[name] = val;
      }
      return FeedHtmlElement(tag: 'img', attributes: attrs);
    }

    if (tag == 'a') {
      final href = safeFeedLinkUri(rawAttrs['href']);
      if (href == null) {
        return null;
      }
      final attrs = <String, String>{'href': href.toString()};
      final title = rawAttrs['title'];
      if (title != null && title.isNotEmpty) {
        attrs['title'] = title;
      }
      return FeedHtmlElement(
        tag: 'a',
        attributes: attrs,
        children: List.unmodifiable(children),
      );
    }

    return FeedHtmlElement(
      tag: tag,
      attributes: Map.unmodifiable(rawAttrs),
      children: List.unmodifiable(children),
    );
  }

  void _skipUntilClosing(String tag) {
    final target = '</$tag';
    while (pos < input.length) {
      final idx = input.toLowerCase().indexOf(target, pos);
      if (idx < 0) {
        pos = input.length;
        return;
      }
      var end = idx + target.length;
      if (end < input.length &&
          !_isSpaceCode(input.codeUnitAt(end)) &&
          input.codeUnitAt(end) != 0x3E /* '>' */ ) {
        pos = end;
        continue;
      }
      while (end < input.length && input.codeUnitAt(end) != 0x3E) {
        end++;
      }
      pos = end < input.length ? end + 1 : input.length;
      return;
    }
  }

  String? _readClosingTag() {
    var i = pos + 2;
    while (i < input.length && _isTagNameChar(input.codeUnitAt(i))) {
      i++;
    }
    if (i == pos + 2) return null;
    final tag = input.substring(pos + 2, i).toLowerCase();
    while (i < input.length && input.codeUnitAt(i) != 0x3E /* '>' */ ) {
      i++;
    }
    pos = i < input.length ? i + 1 : input.length;
    return tag;
  }

  ({String tag, Map<String, String> attrs, bool selfClosing})?
  _readOpeningTag() {
    var i = pos + 1;
    while (i < input.length && _isTagNameChar(input.codeUnitAt(i))) {
      i++;
    }
    if (i == pos + 1) return null;
    final tag = input.substring(pos + 1, i).toLowerCase();
    final attrs = <String, String>{};
    var selfClosing = false;

    while (i < input.length) {
      while (i < input.length && _isSpaceCode(input.codeUnitAt(i))) {
        i++;
      }
      if (i >= input.length) break;
      final ch = input.codeUnitAt(i);
      if (ch == 0x3E /* '>' */ ) {
        i++;
        break;
      }
      if (ch == 0x2F /* '/' */ ) {
        if (i + 1 < input.length && input.codeUnitAt(i + 1) == 0x3E) {
          selfClosing = true;
          i += 2;
          break;
        }
        i++;
        continue;
      }

      final nameStart = i;
      while (i < input.length) {
        final c = input.codeUnitAt(i);
        if (_isSpaceCode(c) || c == 0x3D || c == 0x3E || c == 0x2F) break;
        i++;
      }
      final name = input.substring(nameStart, i).toLowerCase();
      while (i < input.length && _isSpaceCode(input.codeUnitAt(i))) {
        i++;
      }
      var value = '';
      if (i < input.length && input.codeUnitAt(i) == 0x3D /* '=' */ ) {
        i++;
        while (i < input.length && _isSpaceCode(input.codeUnitAt(i))) {
          i++;
        }
        if (i < input.length &&
            (input.codeUnitAt(i) == 0x22 /* '"' */ ||
                input.codeUnitAt(i) == 0x27 /* '\'' */ )) {
          final quote = input.codeUnitAt(i);
          i++;
          final valStart = i;
          while (i < input.length && input.codeUnitAt(i) != quote) {
            i++;
          }
          value = _decodeHtmlEntities(input.substring(valStart, i));
          if (i < input.length) i++;
        } else {
          final valStart = i;
          while (i < input.length &&
              !_isSpaceCode(input.codeUnitAt(i)) &&
              input.codeUnitAt(i) != 0x3E) {
            i++;
          }
          value = _decodeHtmlEntities(input.substring(valStart, i));
        }
      }
      if (name.isNotEmpty) {
        attrs[name] = value;
      }
    }

    pos = i;
    return (tag: tag, attrs: attrs, selfClosing: selfClosing);
  }

  void _appendText(List<FeedHtmlNode> nodes, String raw) {
    final decoded = _decodeHtmlEntities(raw);
    if (decoded.isEmpty) return;
    if (nodes.isNotEmpty && nodes.last is FeedHtmlText) {
      final prev = nodes.removeLast() as FeedHtmlText;
      nodes.add(FeedHtmlText(prev.text + decoded));
    } else {
      nodes.add(FeedHtmlText(decoded));
    }
  }
}

bool _isSpaceCode(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;

bool _isTagNameChar(int c) =>
    (c >= 0x61 && c <= 0x7A) ||
    (c >= 0x41 && c <= 0x5A) ||
    (c >= 0x30 && c <= 0x39) ||
    c == 0x2D;

final RegExp _entityPattern = RegExp(
  r'&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z][a-zA-Z0-9]+);',
);

const Map<String, String> _namedEntities = {
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': '\u00A0',
  'mdash': '\u2014',
  'ndash': '\u2013',
  'hellip': '\u2026',
  'lsquo': '\u2018',
  'rsquo': '\u2019',
  'ldquo': '\u201C',
  'rdquo': '\u201D',
  'laquo': '\u00AB',
  'raquo': '\u00BB',
  'copy': '\u00A9',
  'reg': '\u00AE',
  'trade': '\u2122',
  'times': '\u00D7',
  'divide': '\u00F7',
  'plusmn': '\u00B1',
  'bull': '\u2022',
  'middot': '\u00B7',
};

String _decodeHtmlEntities(String text) {
  if (!text.contains('&')) return text;
  return text.replaceAllMapped(_entityPattern, (match) {
    final token = match.group(1)!;
    if (token.startsWith('#x') || token.startsWith('#X')) {
      final code = int.tryParse(token.substring(2), radix: 16);
      if (code != null && _isSafeUnicodeScalar(code)) {
        return String.fromCharCode(code);
      }
      return match.group(0)!;
    }
    if (token.startsWith('#')) {
      final code = int.tryParse(token.substring(1));
      if (code != null && _isSafeUnicodeScalar(code)) {
        return String.fromCharCode(code);
      }
      return match.group(0)!;
    }
    return _namedEntities[token.toLowerCase()] ?? match.group(0)!;
  });
}

bool _isSafeUnicodeScalar(int code) =>
    code > 0 && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF);

/// Extracts a concise plain-text preview snippet from sanitized HTML [html].
String feedPlainTextExcerpt(String html, {int maxChars = 160}) {
  if (html.trim().isEmpty) return '';
  final nodes = parseSanitizedFeedHtml(html);
  final buffer = StringBuffer();

  void visit(List<FeedHtmlNode> items) {
    for (final node in items) {
      if (buffer.length >= maxChars + 16) return;
      if (node is FeedHtmlText) {
        buffer.write(node.text);
      } else if (node is FeedHtmlElement) {
        if (node.tag == 'br' || node.tag == 'p' || node.tag == 'li') {
          buffer.write(' ');
        }
        visit(node.children);
        if (node.tag == 'p' || node.tag == 'li' || node.tag == 'blockquote') {
          buffer.write(' ');
        }
      }
    }
  }

  visit(nodes);
  final collapsed = buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (collapsed.length <= maxChars) return collapsed;
  return '${collapsed.substring(0, maxChars).trimRight()}…';
}

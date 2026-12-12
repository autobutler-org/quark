/// A web address found in a message: the half-open range `[start, end)` of
/// the text it covers, and the address a tap opens.
typedef ChatMessageLink = ({int start, int end, Uri uri});

/// How chat finds web addresses in text, shared by the message list, the
/// composer and the app, so a link, the composer's preview card and the card
/// a reader is shown all agree on which address a message carries.
///
/// Only `http://`, `https://` and a bare `www.` at the start of a word count;
/// `www.` opens as `https://`. Sentence punctuation after an address is left
/// out of it, as is a closing bracket whose opener is outside it. A candidate
/// that does not parse to an http(s) address with a host is not a link.
abstract final class ChatLinks {
  static final RegExp _candidate = RegExp(
    r'(?<![A-Za-z0-9.@/])(?:https?://|www\.)[^\s<>]+',
    caseSensitive: false,
  );

  /// The web addresses in [text], in order.
  static List<ChatMessageLink> linksIn(String text) {
    final links = <ChatMessageLink>[];
    for (final match in _candidate.allMatches(text)) {
      var url = match.group(0)!;
      while (url.isNotEmpty) {
        final last = url[url.length - 1];
        final unopened =
            (last == ')' && _count(url, ')') > _count(url, '(')) ||
            (last == ']' && _count(url, ']') > _count(url, '['));
        if (!unopened && !'.,;:!?\'"'.contains(last)) break;
        url = url.substring(0, url.length - 1);
      }
      final bare = url.toLowerCase().startsWith('www.');
      final uri = Uri.tryParse(bare ? 'https://$url' : url);
      if (uri == null ||
          !(uri.isScheme('http') || uri.isScheme('https')) ||
          uri.host.isEmpty ||
          (bare && uri.host.length <= 'www.'.length)) {
        continue;
      }
      links.add((start: match.start, end: match.start + url.length, uri: uri));
    }
    return List.unmodifiable(links);
  }

  /// The first web address in [text], the one a link preview is for, or
  /// null when it has none.
  static Uri? firstIn(String text) => linksIn(text).firstOrNull?.uri;

  static int _count(String text, String char) => char.allMatches(text).length;
}

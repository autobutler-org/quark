import '../../chat/chat_links.dart';

/// A tappable span found in a calendar event's notes: either a web address
/// ([EventNoteUrl]) or a phone number ([EventNotePhone]).
sealed class EventNoteSpan {
  /// Creates a span covering `[start, end)` in the source text.
  const EventNoteSpan({required this.start, required this.end});

  /// Inclusive start index in the source notes.
  final int start;

  /// Exclusive end index in the source notes.
  final int end;
}

/// A web address found in event notes.
final class EventNoteUrl extends EventNoteSpan {
  /// Creates a web link span targeting [uri].
  const EventNoteUrl({
    required super.start,
    required super.end,
    required this.uri,
  });

  /// The parsed `http` or `https` address to open.
  final Uri uri;
}

/// A phone number found in event notes.
final class EventNotePhone extends EventNoteSpan {
  /// Creates a phone span targeting [number].
  const EventNotePhone({
    required super.start,
    required super.end,
    required this.number,
  });

  /// Digits with optional leading `+`, ready for a `tel:` URI.
  final String number;
}

/// Finds web links and phone numbers in plain event notes, in order, without
/// overlaps (#4823).
///
/// Web links follow [ChatLinks.linksIn] (`http://`, `https://`, and bare
/// `www.`). Phone numbers are found only in the text outside web links and
/// exclude dates (`2026-12-16`), IPv4 addresses, times, currency amounts, and
/// short bare numbers.
abstract final class EventNoteLinks {
  static final RegExp _phoneCandidate = RegExp(
    r'(?<![A-Za-z0-9+$.:])(?:\+?[\d(][\d\s.\-()]{5,}\d)(?![A-Za-z0-9:])',
  );
  static final RegExp _isoDate = RegExp(
    r'^(?:19|20)\d{2}[-.](?:0[1-9]|1[0-2])[-.](?:0[1-9]|[12]\d|3[01])$',
  );
  static final RegExp _nonDigit = RegExp(r'\D');

  /// All detected web links and phone numbers in [text], sorted by start
  /// offset. Set [includeLinks] or [includePhones] false to skip a kind.
  static List<EventNoteSpan> findIn(
    String text, {
    bool includeLinks = true,
    bool includePhones = true,
  }) {
    final urls = ChatLinks.linksIn(text);
    final spans = <EventNoteSpan>[
      if (includeLinks)
        for (final link in urls)
          EventNoteUrl(start: link.start, end: link.end, uri: link.uri),
    ];

    if (includePhones) {
      var cursor = 0;
      for (final url in urls) {
        if (url.start > cursor) {
          _addPhones(text, cursor, url.start, spans);
        }
        cursor = url.end;
      }
      if (cursor < text.length) {
        _addPhones(text, cursor, text.length, spans);
      }
    }

    spans.sort((a, b) => a.start.compareTo(b.start));
    return List.unmodifiable(spans);
  }

  static void _addPhones(
    String fullText,
    int sliceStart,
    int sliceEnd,
    List<EventNoteSpan> out,
  ) {
    final slice = fullText.substring(sliceStart, sliceEnd);
    for (final match in _phoneCandidate.allMatches(slice)) {
      var raw = match.group(0)!;
      var offset = sliceStart + match.start;

      // Strip an unmatched leading '(' such as "Call (555-0199)".
      while (raw.startsWith('(') && _count(raw, '(') > _count(raw, ')')) {
        raw = raw.substring(1);
        offset++;
      }

      if (raw.contains('\n') || raw.contains('\r') || raw.contains('  ')) {
        continue;
      }
      if (!_parensBalanced(raw)) continue;
      if (_isoDate.hasMatch(raw)) continue;
      if (_count(raw, '.') == 3) continue;

      final digits = raw.replaceAll(_nonDigit, '');
      if (digits.length < 7 || digits.length > 15) continue;

      final hasPlus = raw.startsWith('+');
      final hasSeparator =
          raw.contains('-') ||
          raw.contains('.') ||
          raw.contains(' ') ||
          raw.contains('(');
      if (!hasPlus &&
          !hasSeparator &&
          (digits.length < 10 || digits.length > 11)) {
        continue;
      }

      out.add(
        EventNotePhone(
          start: offset,
          end: offset + raw.length,
          number: hasPlus ? '+$digits' : digits,
        ),
      );
    }
  }

  static int _count(String text, String char) => char.allMatches(text).length;

  static bool _parensBalanced(String text) {
    var depth = 0;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (ch == '(') {
        depth++;
        if (depth > 1) return false;
      } else if (ch == ')') {
        depth--;
        if (depth < 0) return false;
      }
    }
    return depth == 0;
  }
}

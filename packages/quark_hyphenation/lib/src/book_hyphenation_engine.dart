import 'dart:typed_data';

/// Unicode soft hyphen (`U+00AD`), invisible mid-line and rendered as `-` at
/// line breaks by native Flutter text layout.
const String bookSoftHyphen = '\u00AD';

/// Pure-Dart Knuth-Liang hyphenation engine (#4858).
///
/// Builds an in-memory prefix trie from TeX `hyph-utf8` `.pat.txt` patterns
/// (and optional `.hyp.txt` exception lines), caches per-word results in a
/// bounded map, and enforces typographic hygiene rules:
/// - respects each language's [leftMin] and [rightMin] and skips words shorter
///   than [minWordLength] letters;
/// - skips URLs, domains, email addresses, file paths, tokens with digits,
///   ALL-CAPS acronyms, and words that already carry a publisher soft hyphen;
/// - hyphenates each component of a hard-hyphenated compound independently;
/// - never breaks immediately before or after an apostrophe.
class BookHyphenationEngine {
  /// Builds an engine from raw `.pat.txt` [patternsText] and optional
  /// `.hyp.txt` [exceptionsText].
  factory BookHyphenationEngine.parse({
    required String languageId,
    required String patternsText,
    String? exceptionsText,
    int leftMin = 2,
    int rightMin = 2,
    int minWordLength = defaultMinWordLength,
    int maxCacheEntries = defaultMaxCacheEntries,
  }) {
    final root = _TrieNode();
    for (final rawLine in patternsText.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('%')) continue;
      _insertPattern(root, line);
    }

    final exceptions = <String, List<int>>{};
    if (exceptionsText != null && exceptionsText.isNotEmpty) {
      for (final rawLine in exceptionsText.split('\n')) {
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith('%')) continue;
        final parts = line.toLowerCase().split('-');
        final key = parts.join();
        if (key.isEmpty) continue;
        final offsets = <int>[];
        var cursor = 0;
        for (var i = 0; i < parts.length - 1; i++) {
          cursor += parts[i].length;
          if (cursor > 0 && cursor < key.length) {
            offsets.add(cursor);
          }
        }
        exceptions[key] = List<int>.unmodifiable(offsets);
      }
    }

    return BookHyphenationEngine._(
      languageId: languageId,
      root: root,
      exceptions: exceptions,
      leftMin: leftMin,
      rightMin: rightMin,
      minWordLength: minWordLength,
      maxCacheEntries: maxCacheEntries,
    );
  }

  BookHyphenationEngine._({
    required this.languageId,
    required _TrieNode root,
    required Map<String, List<int>> exceptions,
    required this.leftMin,
    required this.rightMin,
    required this.minWordLength,
    required this.maxCacheEntries,
  }) : _root = root,
       _exceptions = exceptions;

  /// Default minimum letter count for a word to be considered for hyphenation.
  static const int defaultMinWordLength = 5;

  /// Default maximum cached unique words per language engine.
  static const int defaultMaxCacheEntries = 8192;

  /// Canonical language identifier (e.g. `'en-us'`, `'de-1996'`).
  final String languageId;

  /// Minimum code units kept before the first hyphenation point.
  final int leftMin;

  /// Minimum code units kept after the last hyphenation point.
  final int rightMin;

  /// Minimum number of letters required before a word may be hyphenated.
  final int minWordLength;

  /// Maximum entries kept in the per-engine word cache before clearing.
  final int maxCacheEntries;

  final _TrieNode _root;
  final Map<String, List<int>> _exceptions;
  final Map<String, List<int>> _cache = {};

  /// Number of entries currently held in the word cache (for diagnostics and
  /// tests).
  int get cacheSize => _cache.length;

  /// Returns sorted UTF-16 code-unit offsets inside [word] where soft hyphens
  /// may be inserted, or an empty list when [word] should not be hyphenated.
  List<int> breakOffsetsForWord(String word) {
    if (word.length < minWordLength) return const [];
    if (word.contains(bookSoftHyphen)) return const [];

    // Count letters and check digits / casing in one pass.
    var letterCount = 0;
    var hasLower = false;
    var hasUpper = false;
    for (var i = 0; i < word.length; i++) {
      final cu = word.codeUnitAt(i);
      if (_isAsciiDigit(cu)) return const [];
      if (_isApostrophe(cu)) continue;
      final ch = word[i];
      if (!_letterPattern.hasMatch(ch)) return const [];
      letterCount++;
      final lower = ch.toLowerCase();
      final upper = ch.toUpperCase();
      if (ch != upper) hasLower = true;
      if (ch != lower) hasUpper = true;
    }

    if (letterCount < minWordLength) return const [];
    // Skip ALL-CAPS acronyms (e.g. NASA, UNESCO).
    if (hasUpper && !hasLower && letterCount >= 2) return const [];

    final normalized = _normalizeForLookup(word);
    // Guard against Unicode case folds that change UTF-16 code-unit length
    // (such as Turkish dotted İ -> i + combining dot).
    if (normalized.length != word.length) return const [];

    final cached = _cache[normalized];
    if (cached != null) return cached;

    final computed = _computeWordBreaks(normalized);
    if (_cache.length >= maxCacheEntries) {
      _cache.clear();
    }
    _cache[normalized] = computed;
    return computed;
  }

  /// Inserts [bookSoftHyphen] at every valid hyphenation point in [word].
  String hyphenateWord(String word) {
    final offsets = breakOffsetsForWord(word);
    if (offsets.isEmpty) return word;
    return _insertSoftHyphens(word, offsets);
  }

  /// Returns sorted UTF-16 code-unit offsets inside [text] where
  /// [bookSoftHyphen] may be inserted across all eligible prose words.
  List<int> breakOffsetsForText(String text) {
    if (text.length < minWordLength) return const [];
    final offsets = <int>[];
    final len = text.length;
    var i = 0;
    while (i < len) {
      while (i < len && _isWhitespace(text.codeUnitAt(i))) {
        i++;
      }
      if (i >= len) break;
      final tokenStart = i;
      while (i < len && !_isWhitespace(text.codeUnitAt(i))) {
        i++;
      }
      final tokenEnd = i;
      if (tokenEnd - tokenStart < minWordLength) continue;
      final token = text.substring(tokenStart, tokenEnd);
      if (_isSkippedToken(token)) continue;
      _collectTokenBreaks(token, tokenStart, offsets);
    }
    return offsets;
  }

  /// Returns [text] with [bookSoftHyphen] inserted at every eligible word
  /// break point.
  String hyphenateText(String text) {
    final offsets = breakOffsetsForText(text);
    if (offsets.isEmpty) return text;
    return _insertSoftHyphens(text, offsets);
  }

  void _collectTokenBreaks(String token, int baseOffset, List<int> out) {
    final len = token.length;
    var i = 0;
    while (i < len) {
      // Advance to the start of a letter/digit/soft-hyphen span.
      while (i < len && !_isSpanChar(token, i)) {
        i++;
      }
      if (i >= len) break;
      final spanStart = i;
      while (i < len && _isSpanChar(token, i)) {
        i++;
      }
      var spanEnd = i;

      // Trim leading or trailing apostrophes (which act as quotes rather than
      // word-internal elisions).
      while (spanStart < spanEnd &&
          _isApostrophe(token.codeUnitAt(spanEnd - 1))) {
        spanEnd--;
      }
      var trimmedStart = spanStart;
      while (trimmedStart < spanEnd &&
          _isApostrophe(token.codeUnitAt(trimmedStart))) {
        trimmedStart++;
      }
      if (spanEnd - trimmedStart < minWordLength) continue;

      final segment = token.substring(trimmedStart, spanEnd);
      final breaks = breakOffsetsForWord(segment);
      for (final b in breaks) {
        out.add(baseOffset + trimmedStart + b);
      }
    }
  }

  List<int> _computeWordBreaks(String normalized) {
    final exception = _exceptions[normalized];
    if (exception != null) {
      return _filterApostropheAdjacent(normalized, exception);
    }

    final wordLen = normalized.length;
    if (wordLen < leftMin + rightMin) return const [];

    // Wrap word in boundary dots: .word.
    final paddedLen = wordLen + 2;
    final padded = Uint16List(paddedLen);
    padded[0] = _dotCodeUnit;
    for (var i = 0; i < wordLen; i++) {
      padded[i + 1] = normalized.codeUnitAt(i);
    }
    padded[paddedLen - 1] = _dotCodeUnit;

    final points = Uint8List(paddedLen + 1);
    for (var start = 0; start < paddedLen; start++) {
      var node = _root;
      for (var pos = start; pos < paddedLen; pos++) {
        final next = node.children?[padded[pos]];
        if (next == null) break;
        node = next;
        final values = node.values;
        if (values != null) {
          for (var k = 0; k < values.length; k++) {
            final v = values[k];
            if (v > points[start + k]) {
              points[start + k] = v;
            }
          }
        }
      }
    }

    // Offset j in `normalized` corresponds to inter-letter slot `j + 1` in
    // `padded` (since `padded[0]` is `.`).
    final maxBreak = wordLen - rightMin;
    final breaks = <int>[];
    for (var j = leftMin; j <= maxBreak; j++) {
      if ((points[j + 1] & 1) == 1) {
        if (_isAdjacentToApostrophe(normalized, j)) continue;
        breaks.add(j);
      }
    }
    return breaks.isEmpty ? const [] : List<int>.unmodifiable(breaks);
  }

  static List<int> _filterApostropheAdjacent(String word, List<int> offsets) {
    if (offsets.isEmpty) return const [];
    final filtered = <int>[
      for (final pos in offsets)
        if (!_isAdjacentToApostrophe(word, pos)) pos,
    ];
    return filtered.isEmpty ? const [] : List<int>.unmodifiable(filtered);
  }

  static bool _isAdjacentToApostrophe(String word, int pos) {
    if (pos > 0 && _isApostrophe(word.codeUnitAt(pos - 1))) return true;
    if (pos < word.length && _isApostrophe(word.codeUnitAt(pos))) return true;
    return false;
  }

  static void _insertPattern(_TrieNode root, String pattern) {
    final letters = <int>[];
    final values = <int>[0];
    for (var i = 0; i < pattern.length; i++) {
      final cu = pattern.codeUnitAt(i);
      if (cu >= 0x30 && cu <= 0x39) {
        values[values.length - 1] = cu - 0x30;
      } else {
        letters.add(cu);
        values.add(0);
      }
    }
    if (letters.isEmpty) return;

    var node = root;
    for (final cu in letters) {
      final children = node.children ??= <int, _TrieNode>{};
      node = children.putIfAbsent(cu, _TrieNode.new);
    }
    node.values = Uint8List.fromList(values);
  }

  static String _insertSoftHyphens(String text, List<int> offsets) {
    final buf = StringBuffer();
    var cursor = 0;
    for (final offset in offsets) {
      if (offset <= cursor || offset >= text.length) continue;
      buf.write(text.substring(cursor, offset));
      buf.write(bookSoftHyphen);
      cursor = offset;
    }
    buf.write(text.substring(cursor));
    return buf.toString();
  }

  static String _normalizeForLookup(String word) =>
      word.replaceAll('\u2019', "'").toLowerCase();

  /// Skips URLs, email addresses, domains, and file paths at the token level.
  static bool _isSkippedToken(String token) {
    if (token.contains('://') ||
        token.contains('@') ||
        token.contains('/') ||
        token.contains(r'\')) {
      return true;
    }
    final stripped = _stripLeadingOpeningPunctuation(token).toLowerCase();
    if (stripped.startsWith('www.')) return true;
    // Domain-like token with an internal dot between ASCII letters/digits
    // (e.g. "example.com", "quark.local"), without blocking normal sentences
    // where punctuation sits at the end or ellipsis separates words.
    final dotIdx = stripped.indexOf('.');
    if (dotIdx > 0 && dotIdx < stripped.length - 1) {
      final before = stripped.codeUnitAt(dotIdx - 1);
      final after = stripped.codeUnitAt(dotIdx + 1);
      if (_isAsciiAlnum(before) && _isAsciiAlpha(after)) {
        return true;
      }
    }
    return false;
  }

  static String _stripLeadingOpeningPunctuation(String token) {
    var i = 0;
    while (i < token.length) {
      final cu = token.codeUnitAt(i);
      if (cu == 0x28 || // (
          cu == 0x5B || // [
          cu == 0x7B || // {
          cu == 0x22 || // "
          cu == 0x27 || // '
          cu == 0xAB || // «
          cu == 0x2018 || // ‘
          cu == 0x201C) {
        // “
        i++;
      } else {
        break;
      }
    }
    return i == 0 ? token : token.substring(i);
  }

  /// Keeps letters, digits, apostrophes, and soft hyphens together in one
  /// segment so alphanumeric tokens (`20th`, `B2B`) and publisher-hyphenated
  /// words (`en\u00ADcy...`) are inspected whole and skipped cleanly, while
  /// hard hyphens (`-`, `\u2010`), en/em dashes, and punctuation separate
  /// components.
  static bool _isSpanChar(String token, int index) {
    final cu = token.codeUnitAt(index);
    if (cu == 0x00AD || _isApostrophe(cu) || _isAsciiDigit(cu)) return true;
    if ((cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A)) return true;
    if (cu < 0x80) return false;
    return _letterOrDigitPattern.hasMatch(token[index]);
  }

  static const int _dotCodeUnit = 0x2E;

  static final RegExp _letterPattern = RegExp(r'\p{L}', unicode: true);
  static final RegExp _letterOrDigitPattern = RegExp(
    r'[\p{L}\p{N}]',
    unicode: true,
  );

  static bool _isApostrophe(int cu) => cu == 0x27 || cu == 0x2019;
  static bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;
  static bool _isAsciiAlpha(int cu) =>
      (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);
  static bool _isAsciiAlnum(int cu) => _isAsciiAlpha(cu) || _isAsciiDigit(cu);
  static bool _isWhitespace(int cu) =>
      cu == 0x20 ||
      cu == 0x09 ||
      cu == 0x0A ||
      cu == 0x0D ||
      cu == 0x00A0 ||
      cu == 0x2009 ||
      cu == 0x202F;
}

final class _TrieNode {
  Map<int, _TrieNode>? children;
  Uint8List? values;
}

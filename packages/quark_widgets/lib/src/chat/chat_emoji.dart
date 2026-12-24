// cspell:ignore cldr emoji emojis keycap keycaps rofl shortcode shortcodes smiley tada thumbsdown thumbsup zwj
import 'package:flutter/widgets.dart' show StringCharacters;

import 'chat_emoji_catalog.dart';

/// One emoji offered by `:shortcode` autocomplete (#4409).
typedef ChatEmojiSuggestion = ({String shortcode, String emoji, String name});

/// The `:shortcode` query being typed at the caret: [start] is the index of
/// the opening `:`, and [query] is the characters typed after it.
typedef ChatEmojiQuery = ({int start, String query});

/// A completed `:name:` shortcode found at the caret: `[start, end)` covers
/// both colons and the name, and [emoji] is the replacement Unicode text.
typedef ChatEmojiShortcodeMatch = ({int start, int end, String emoji});

/// A household emoji's `:name:` found in a message (#5366): `[start, end)`
/// covers both colons, and [name] is the name between them.
typedef ChatHouseholdEmojiRange = ({int start, int end, String name});

final class _CatalogEntry {
  const _CatalogEntry({
    required this.suggestion,
    required this.isAlias,
    required this.isSkinTone,
  });

  final ChatEmojiSuggestion suggestion;
  final bool isAlias;
  final bool isSkinTone;
}

final class _EmojiIndex {
  const _EmojiIndex({
    required this.entries,
    required this.byShortcode,
    required this.aliasesByEmoji,
    required this.slugByName,
    required this.exactEmojis,
    required this.unqualifiedEmojis,
  });

  final List<_CatalogEntry> entries;
  final Map<String, String> byShortcode;
  final Map<String, List<String>> aliasesByEmoji;
  final Map<String, String> slugByName;
  final Set<String> exactEmojis;
  final Set<String> unqualifiedEmojis;
}

/// Emoji `:shortcode` lookup, autocomplete, catalog search, and big-emoji
/// detection for chat (#4409).
///
/// Emoji sit inside the encrypted plaintext as ordinary Unicode characters, so
/// nothing changes on the Quark or in the protocol: the composer converts
/// `:shortcodes` when inserted, and `ChatMessageBody` draws messages of one to
/// three emoji (ignoring whitespace) at [bigEmojiScale].
///
/// A household emoji (#5366), a picture someone added to the Quark, travels as
/// the text `:name:` instead. The calls that take `household` are given the
/// names the caller holds a picture for; any other `:name:` stays text. A name
/// that is also a built-in shortcode is always the built-in.
abstract final class ChatEmojis {
  /// The maximum number of `:shortcode` suggestions shown at once.
  static const int suggestionLimit = 5;

  /// The maximum number of emoji in a message before it draws at normal size.
  static const int maxBigEmoji = 3;

  /// The scale applied to a message made solely of 1–[maxBigEmoji] emoji.
  static const double bigEmojiScale = 3.0;

  static final RegExp _word = RegExp(r'[\p{L}\p{N}_]', unicode: true);

  /// The longest name a household emoji can have.
  static const int maxHouseholdNameLength = 32;

  static final RegExp _householdName = RegExp(r'^[a-z0-9_-]{2,32}$');
  static final RegExp _householdMark = RegExp(
    ':([a-z0-9_-]{2,32}):',
    caseSensitive: false,
  );
  static final RegExp _shortcodeChar = RegExp(r'^[a-zA-Z0-9_+-]$');
  static final RegExp _nonSlug = RegExp(r'[^a-z0-9]+');
  static final RegExp _edgeUnderscores = RegExp(r'^_+|_+$');

  /// Common aliases expected from other chat apps whose names differ from the
  /// CLDR catalog titles. Each emoji string matches [chatEmojiCatalog].
  static const Map<String, String> _commonAliases = {
    'tada': '🎉',
    '+1': '👍',
    'thumbsup': '👍',
    '-1': '👎',
    'thumbsdown': '👎',
    'heart': '❤️',
    'joy': '😂',
    'rofl': '🤣',
    'smile': '😄',
    'smiley': '😃',
    'grinning': '😀',
    'grin': '😁',
    'laughing': '😆',
    'blush': '😊',
    'wink': '😉',
    'innocent': '😇',
    'sunglasses': '😎',
    'heart_eyes': '😍',
    'kissing_heart': '😘',
    'sweat_smile': '😅',
    'thinking': '🤔',
    'sob': '😭',
    'cry': '😢',
    'clap': '👏',
    'pray': '🙏',
    'wave': '👋',
    'shrug': '🤷',
    '100': '💯',
    'check': '✅',
    'white_check_mark': '✅',
    'x': '❌',
    'poop': '💩',
    'hug': '🤗',
    'party': '🥳',
    'mind_blown': '🤯',
    'stuck_out_tongue': '😛',
  };

  static final _EmojiIndex _index = _buildIndex();

  static _EmojiIndex _buildIndex() {
    final exact = <String>{};
    final unqualified = <String>{};
    final nameByEmoji = <String, String>{};
    final slugByName = <String, String>{};

    for (final item in chatEmojiCatalog) {
      exact.add(item.emoji);
      nameByEmoji.putIfAbsent(item.emoji, () => item.name);
      slugByName.putIfAbsent(item.name, () => _slug(item.name));

      final stripped = item.emoji.replaceAll('\uFE0F', '');
      final runes = stripped.runes.toList();
      // Keep single-rune text symbols (©, ®, ™, arrows, ‼) out of the
      // unqualified set so plain text characters never enlarge on their own.
      if (runes.length > 1 || (runes.isNotEmpty && runes.first > 0x25FF)) {
        unqualified.add(stripped);
      }
    }

    final byShortcode = <String, String>{};
    final aliasesByEmoji = <String, List<String>>{};
    final aliasEntries = <_CatalogEntry>[];

    for (final entry in _commonAliases.entries) {
      final shortcode = entry.key;
      final emoji = entry.value;
      final name = nameByEmoji[emoji];
      if (name == null) continue;
      byShortcode[shortcode] = emoji;
      (aliasesByEmoji[emoji] ??= []).add(shortcode);
      aliasEntries.add(
        _CatalogEntry(
          suggestion: (shortcode: shortcode, emoji: emoji, name: name),
          isAlias: true,
          isSkinTone: false,
        ),
      );
    }

    final baseEntries = <_CatalogEntry>[];
    final skinEntries = <_CatalogEntry>[];
    for (final item in chatEmojiCatalog) {
      final slug = slugByName[item.name]!;
      byShortcode.putIfAbsent(slug, () => item.emoji);
      final isSkin = _hasSkinToneModifier(item.emoji);
      final target = isSkin ? skinEntries : baseEntries;
      target.add(
        _CatalogEntry(
          suggestion: (shortcode: slug, emoji: item.emoji, name: item.name),
          isAlias: false,
          isSkinTone: isSkin,
        ),
      );
    }

    return _EmojiIndex(
      entries: [...aliasEntries, ...baseEntries, ...skinEntries],
      byShortcode: byShortcode,
      aliasesByEmoji: aliasesByEmoji,
      slugByName: slugByName,
      exactEmojis: exact,
      unqualifiedEmojis: unqualified,
    );
  }

  static String _slug(String name) => name
      .toLowerCase()
      .replaceAll(_nonSlug, '_')
      .replaceAll(_edgeUnderscores, '');

  static bool _hasSkinToneModifier(String text) =>
      text.runes.any((r) => r >= 0x1F3FB && r <= 0x1F3FF);

  static bool _isWordAt(String text, int index) => _word.hasMatch(text[index]);

  static bool _startsWord(String text, int start) {
    if (start == 0) return true;
    final prev = text[start - 1];
    return !_isWordAt(text, start - 1) && prev != ':' && prev != '/';
  }

  static bool _isEscaped(String text, int index) {
    var slashes = 0;
    for (var i = index - 1; i >= 0 && text[i] == r'\'; i--) {
      slashes++;
    }
    return slashes.isOdd;
  }

  /// Whether [offset] in [text] lies inside an inline code span or a fenced
  /// code block (opened by ```` ``` ```` or `~~~`).
  ///
  /// Both closed code spans/blocks and unclosed spans currently being typed are
  /// treated as code so shortcodes are never converted while writing code.
  static bool isInsideCode(String text, int offset) {
    if (offset <= 0 || text.isEmpty) return false;
    final clamped = offset > text.length ? text.length : offset;

    var lineStart = 0;
    String? fenceChar;
    var fenceLen = 0;
    var blockStart = 0;

    while (lineStart <= clamped) {
      final nl = text.indexOf('\n', lineStart);
      final lineEnd = nl < 0 ? text.length : nl;
      var stripped = text.substring(lineStart, lineEnd);

      // Strip leading blockquote markers (`>`) and up to 3 spaces of indent.
      while (true) {
        var spaces = 0;
        while (spaces < 3 &&
            spaces < stripped.length &&
            stripped[spaces] == ' ') {
          spaces++;
        }
        final after = stripped.substring(spaces);
        if (after.startsWith('>')) {
          stripped = after.length > 1 && after[1] == ' '
              ? after.substring(2)
              : after.substring(1);
          continue;
        }
        stripped = after;
        break;
      }

      if (fenceChar == null) {
        final first = stripped.isEmpty ? '' : stripped[0];
        if (first == '`' || first == '~') {
          var len = 0;
          while (len < stripped.length && stripped[len] == first) {
            len++;
          }
          if (len >= 3) {
            final info = stripped.substring(len);
            if (first != '`' || !info.contains('`')) {
              fenceChar = first;
              fenceLen = len;
              if (clamped <= lineEnd) return true;
              lineStart = lineEnd + 1;
              continue;
            }
          }
        }
      } else {
        final first = stripped.isEmpty ? '' : stripped[0];
        var closed = false;
        if (first == fenceChar) {
          var len = 0;
          while (len < stripped.length && stripped[len] == fenceChar) {
            len++;
          }
          if (len >= fenceLen && stripped.substring(len).trim().isEmpty) {
            closed = true;
          }
        }
        if (closed) {
          fenceChar = null;
          fenceLen = 0;
          if (nl >= 0 && nl + 1 <= clamped) {
            blockStart = nl + 1;
          }
          if (clamped <= lineEnd) return false;
          lineStart = lineEnd + 1;
          continue;
        }
        if (clamped <= lineEnd) return true;
      }

      if (clamped <= lineEnd) break;
      lineStart = lineEnd + 1;
    }

    int? openTicks;
    var i = blockStart;
    while (i < clamped) {
      final ch = text[i];
      if (ch == '\n') {
        var j = i + 1;
        while (j < clamped && (text[j] == ' ' || text[j] == '\t')) {
          j++;
        }
        if (j < clamped && text[j] == '\n') {
          openTicks = null;
        }
        i++;
        continue;
      }
      if (openTicks == null && ch == r'\') {
        i += 2;
        continue;
      }
      if (ch == '`') {
        var run = 0;
        while (i + run < text.length && text[i + run] == '`') {
          run++;
        }
        if (openTicks == null) {
          if (i + run > clamped) return false;
          openTicks = run;
        } else if (run == openTicks) {
          openTicks = null;
        }
        i += run;
        continue;
      }
      i++;
    }
    return openTicks != null;
  }

  /// The emoji whose `:shortcode` matches [shortcode] exactly (without
  /// surrounding colons, ignoring case), or null if unknown.
  static String? lookup(String shortcode) {
    final key = shortcode.trim().toLowerCase();
    return key.isEmpty ? null : _index.byShortcode[key];
  }

  /// Whether [name] can name a household emoji: 2 to
  /// [maxHouseholdNameLength] of `a-z`, `0-9`, `_` and `-`. It may still be a
  /// built-in shortcode, which [lookup] finds.
  static bool isHouseholdName(String name) => _householdName.hasMatch(name);

  /// The `:name:`s in [text] that name one of [household], in order. Two in a
  /// row, `:our-dog::our-dog:`, are two. Letter case is ignored.
  static List<ChatHouseholdEmojiRange> householdIn(
    String text,
    Iterable<String> household,
  ) {
    if (household.isEmpty) return const [];
    final found = <ChatHouseholdEmojiRange>[];
    var at = text.indexOf(':');
    while (at >= 0) {
      final match = _householdMark.matchAsPrefix(text, at);
      final name = match?.group(1)!.toLowerCase();
      final known =
          name != null && household.contains(name) && lookup(name) == null;
      if (known) found.add((start: at, end: match!.end, name: name));
      // An unknown name's closing colon may open the next one.
      at = text.indexOf(':', known ? match!.end : at + 1);
    }
    return found;
  }

  /// The name in [household] that [reaction] is, or null for any other
  /// reaction, a built-in emoji or a `:name:` with no picture.
  static String? householdReaction(
    String reaction,
    Iterable<String> household,
  ) {
    final found = householdIn(reaction, household).firstOrNull;
    return found != null && found.start == 0 && found.end == reaction.length
        ? found.name
        : null;
  }

  /// The names in [household] that contain [query], ignoring case, in the
  /// order given, without any that is a built-in shortcode.
  static List<String> searchHousehold(
    String query,
    Iterable<String> household,
  ) {
    final q = query.trim().toLowerCase();
    return [
      for (final name in household)
        if (name.contains(q) && lookup(name) == null) name,
    ];
  }

  /// Catalog entries whose CLDR name, CLDR slug, or common shortcode alias
  /// matches [query] (ignoring case), in catalog order.
  static List<ChatEmoji> searchCatalog(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return chatEmojiCatalog;
    final index = _index;
    return [
      for (final item in chatEmojiCatalog)
        if (_matchesCatalog(item, q, index)) item,
    ];
  }

  static bool _matchesCatalog(ChatEmoji item, String q, _EmojiIndex index) {
    if (item.name.toLowerCase().contains(q)) return true;
    final slug = index.slugByName[item.name]!;
    if (slug.contains(q)) return true;
    final aliases = index.aliasesByEmoji[item.emoji];
    return aliases != null && aliases.any((alias) => alias.contains(q));
  }

  /// The `:shortcode` query being typed in [text] at [caret], or null when
  /// [caret] is not in a shortcode with at least two characters after `:`,
  /// does not start a word, or sits inside code.
  static ChatEmojiQuery? queryAt(String text, int caret) {
    if (caret <= 0 || caret > text.length) return null;
    var start = caret - 1;
    while (start >= 0 && _shortcodeChar.hasMatch(text[start])) {
      start--;
    }
    if (start < 0 || text[start] != ':') return null;
    if (caret - (start + 1) < 2) return null;
    if (!_startsWord(text, start) || _isEscaped(text, start)) return null;
    if (isInsideCode(text, start)) return null;
    return (start: start, query: text.substring(start + 1, caret));
  }

  /// A completed `:name:` immediately ending at [caret] in [text], or null
  /// when none matches a known shortcode or the cursor sits inside code.
  static ChatEmojiShortcodeMatch? completeShortcodeBefore(
    String text,
    int caret,
  ) {
    if (caret < 3 || caret > text.length || text[caret - 1] != ':') {
      return null;
    }
    var start = caret - 2;
    while (start >= 0 && _shortcodeChar.hasMatch(text[start])) {
      start--;
    }
    if (start < 0 || text[start] != ':') return null;
    final name = text.substring(start + 1, caret - 1);
    if (name.isEmpty) return null;
    if (!_startsWord(text, start) || _isEscaped(text, start)) return null;
    if (isInsideCode(text, start)) return null;
    final emoji = lookup(name);
    if (emoji == null) return null;
    return (start: start, end: caret, emoji: emoji);
  }

  /// Up to [limit] suggestions matching [query], ranked so exact shortcodes,
  /// common aliases, and base emoji appear before substring and skin-tone
  /// matches, deduplicated by emoji.
  ///
  /// The names in [household] that match rank ahead of the built-in emoji that
  /// match as well. Such a suggestion's `emoji` is its `:name:`, the text to
  /// insert.
  static List<ChatEmojiSuggestion> matching(
    String query, {
    int limit = suggestionLimit,
    Iterable<String> household = const [],
  }) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty || limit <= 0) return const [];

    final buckets = [for (var i = 0; i < 6; i++) <ChatEmojiSuggestion>[]];
    for (final name in searchHousehold(q, household)) {
      buckets[name.startsWith(q) ? 1 : 3].add((
        shortcode: name,
        emoji: ':$name:',
        name: 'Custom emoji',
      ));
    }
    for (final entry in _index.entries) {
      final s = entry.suggestion;
      final sc = s.shortcode;
      final name = s.name.toLowerCase();
      if (sc == q) {
        buckets[0].add(s);
      } else if (entry.isAlias && sc.startsWith(q)) {
        buckets[1].add(s);
      } else if (!entry.isSkinTone && sc.startsWith(q)) {
        buckets[2].add(s);
      } else if (!entry.isSkinTone &&
          (sc.contains('_$q') || sc.contains(q) || name.contains(q))) {
        buckets[3].add(s);
      } else if (entry.isSkinTone && sc.startsWith(q)) {
        buckets[4].add(s);
      } else if (entry.isSkinTone && (sc.contains(q) || name.contains(q))) {
        buckets[5].add(s);
      }
    }

    final out = <ChatEmojiSuggestion>[];
    final seen = <String>{};
    for (final bucket in buckets) {
      for (final suggestion in bucket) {
        if (!seen.add(suggestion.emoji)) continue;
        out.add(suggestion);
        if (out.length >= limit) return out;
      }
    }
    return out;
  }

  /// Whether [text] consists exclusively of 1 to [maxBigEmoji] emoji (ignoring
  /// whitespace), counting multi-codepoint ZWJ and skin-tone sequences as one,
  /// and each `:name:` of [household] as one.
  static bool isBigEmojiOnly(
    String text, {
    Iterable<String> household = const [],
  }) {
    final pictures = householdIn(text, household);
    var count = pictures.length;
    if (count > maxBigEmoji) return false;
    var rest = text;
    for (final picture in pictures.reversed) {
      rest = rest.replaceRange(picture.start, picture.end, ' ');
    }
    for (final cluster in rest.characters) {
      if (cluster.trim().isEmpty) continue;
      if (!_isEmojiCluster(cluster)) return false;
      count++;
      if (count > maxBigEmoji) return false;
    }
    return count >= 1;
  }

  static bool _isEmojiCluster(String cluster) {
    if (cluster.contains('\uFE0E')) return false;
    final index = _index;
    if (index.exactEmojis.contains(cluster)) return true;

    final stripped = cluster.replaceAll('\uFE0F', '');
    if (index.unqualifiedEmojis.contains(stripped)) return true;

    // Skin-tone modifiers combined with base/ZWJ emoji not individually listed
    // in the catalog still count as one emoji.
    final base = String.fromCharCodes(
      stripped.runes.where((r) => r < 0x1F3FB || r > 0x1F3FF),
    );
    if (base.isNotEmpty && index.unqualifiedEmojis.contains(base)) return true;

    if (cluster.contains('\u200D')) {
      final parts = stripped.split('\u200D');
      if (parts.length > 1 && parts.every(_hasEmojiSegment)) return true;
    }
    return false;
  }

  static bool _hasEmojiSegment(String segment) {
    if (segment.isEmpty) return false;
    var hasEmoji = false;
    for (final r in segment.runes) {
      if ((r >= 0x30 && r <= 0x39) ||
          (r >= 0x41 && r <= 0x5A) ||
          (r >= 0x61 && r <= 0x7A)) {
        return false;
      }
      if ((r >= 0x1F000 && r <= 0x1FAFF) || (r >= 0x2600 && r <= 0x27BF)) {
        hasEmoji = true;
      }
    }
    return hasEmoji;
  }
}

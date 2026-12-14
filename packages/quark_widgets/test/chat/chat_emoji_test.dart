// cspell:ignore cldr keycap shortcodes tada thumbsdown thumbsup
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Unit tests for [ChatEmojis] shortcodes, code-context detection, and
/// big-emoji counting (#4409).
void main() {
  group('lookup & matching', () {
    test('resolves common aliases and CLDR slugs regardless of case', () {
      expect(ChatEmojis.lookup('tada'), '🎉');
      expect(ChatEmojis.lookup('TADA'), '🎉');
      expect(ChatEmojis.lookup('party_popper'), '🎉');
      expect(ChatEmojis.lookup('+1'), '👍');
      expect(ChatEmojis.lookup('thumbsup'), '👍');
      expect(ChatEmojis.lookup('thumbs_up'), '👍');
      expect(ChatEmojis.lookup('-1'), '👎');
      expect(ChatEmojis.lookup('thumbsdown'), '👎');
      expect(ChatEmojis.lookup('heart'), '❤️');
      expect(ChatEmojis.lookup('joy'), '😂');
      expect(ChatEmojis.lookup('smile'), '😄');
      expect(ChatEmojis.lookup('sunglasses'), '😎');
      expect(ChatEmojis.lookup('ok_hand'), '👌');
      expect(ChatEmojis.lookup('unknown_shortcode_xyz'), isNull);
      expect(ChatEmojis.lookup(''), isNull);
    });

    test('ranks exact/aliases and base emoji ahead of skin tones', () {
      final tada = ChatEmojis.matching('ta');
      expect(tada.first.shortcode, 'tada');
      expect(tada.first.emoji, '🎉');

      final thumbs = ChatEmojis.matching('thumbs');
      expect(thumbs, hasLength(ChatEmojis.suggestionLimit));
      expect(thumbs.first.emoji, '👍');
      expect(thumbs[1].emoji, '👎');
      expect(thumbs.map((s) => s.emoji).toSet().length, thumbs.length);

      expect(ChatEmojis.matching(''), isEmpty);
    });

    test('searchCatalog finds entries by CLDR name and shortcode alias', () {
      expect(
        ChatEmojis.searchCatalog('tada').any((e) => e.emoji == '🎉'),
        isTrue,
      );
      expect(
        ChatEmojis.searchCatalog('ok_hand').any((e) => e.emoji == '👌'),
        isTrue,
      );
      expect(
        ChatEmojis.searchCatalog('party popper').any((e) => e.emoji == '🎉'),
        isTrue,
      );
    });
  });

  group('queryAt & completeShortcodeBefore', () {
    test('requires at least two characters at a word boundary', () {
      expect(ChatEmojis.queryAt(':t', 2), isNull);
      expect(ChatEmojis.queryAt(':ta', 3), (start: 0, query: 'ta'));
      expect(ChatEmojis.queryAt('hi :ta', 6), (start: 3, query: 'ta'));
      expect(ChatEmojis.queryAt('10:30', 5), isNull);
      expect(ChatEmojis.queryAt('foo:bar', 7), isNull);
      expect(ChatEmojis.queryAt('https://example.com', 19), isNull);
      expect(ChatEmojis.queryAt('::ta', 4), isNull);
      expect(ChatEmojis.queryAt(r'\:ta', 4), isNull);
      expect(ChatEmojis.queryAt('🎉:ta', 5), (start: 2, query: 'ta'));
    });

    test('completes :name: into Unicode emoji outside code', () {
      expect(ChatEmojis.completeShortcodeBefore('hi :tada:', 9), (
        start: 3,
        end: 9,
        emoji: '🎉',
      ));
      expect(ChatEmojis.completeShortcodeBefore(':+1:', 4), (
        start: 0,
        end: 4,
        emoji: '👍',
      ));
      expect(ChatEmojis.completeShortcodeBefore(':x:', 3), (
        start: 0,
        end: 3,
        emoji: '❌',
      ));
      expect(ChatEmojis.completeShortcodeBefore('foo:tada:', 9), isNull);
      expect(ChatEmojis.completeShortcodeBefore(':not_real:', 10), isNull);
    });

    test('ignores shortcodes inside inline code and fenced code blocks', () {
      expect(ChatEmojis.queryAt('`:ta', 4), isNull);
      expect(ChatEmojis.queryAt('`:tada:`', 4), isNull);
      expect(ChatEmojis.completeShortcodeBefore('`:tada:', 7), isNull);
      expect(ChatEmojis.completeShortcodeBefore('`:tada:`', 7), isNull);

      expect(ChatEmojis.queryAt('`code` :ta', 10), (start: 7, query: 'ta'));
      expect(ChatEmojis.completeShortcodeBefore('`code` :tada:', 13), (
        start: 7,
        end: 13,
        emoji: '🎉',
      ));

      expect(ChatEmojis.queryAt('```\n:ta', 7), isNull);
      expect(
        ChatEmojis.completeShortcodeBefore('```\n:tada:\n```', 10),
        isNull,
      );
      expect(
        ChatEmojis.completeShortcodeBefore('~~~\n:tada:\n~~~', 10),
        isNull,
      );

      const afterFence = '```\ncode\n```\nhi :tada:';
      expect(
        ChatEmojis.completeShortcodeBefore(afterFence, afterFence.length),
        (start: 16, end: afterFence.length, emoji: '🎉'),
      );

      // An unclosed backtick does not spill across a blank paragraph break.
      const nextParagraph = 'unclosed `backtick\n\nhi :ta';
      expect(ChatEmojis.queryAt(nextParagraph, nextParagraph.length), (
        start: 23,
        query: 'ta',
      ));
    });
  });

  group('isBigEmojiOnly', () {
    test('returns true for 1 to 3 emoji including skin-tone and ZWJ', () {
      expect(ChatEmojis.isBigEmojiOnly('🎉'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('🎉👍❤️'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('  🎉 \n 👍  ❤️  '), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('👍🏽'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('👍🏽👍🏽👍🏽'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('👩‍👩‍👧'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('👩‍👩‍👧 👩‍👩‍👧 👩‍👩‍👧'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('👩🏽‍👩🏿‍👧🏽'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('🇺🇸'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('1️⃣'), isTrue);
      expect(ChatEmojis.isBigEmojiOnly('❤'), isTrue);
    });

    test('returns false for empty, 4+ emoji, mixed text, or symbols', () {
      expect(ChatEmojis.isBigEmojiOnly(''), isFalse);
      expect(ChatEmojis.isBigEmojiOnly('   \n\t '), isFalse);
      expect(ChatEmojis.isBigEmojiOnly('🎉👍❤️🔥'), isFalse);
      expect(ChatEmojis.isBigEmojiOnly('👍🏽👍🏽👍🏽👍🏽'), isFalse);
      expect(
        ChatEmojis.isBigEmojiOnly('👩‍👩‍👧 👩‍👩‍👧 👩‍👩‍👧 👩‍👩‍👧'),
        isFalse,
      );
      expect(ChatEmojis.isBigEmojiOnly('hi 🎉'), isFalse);
      expect(ChatEmojis.isBigEmojiOnly('🎉!'), isFalse);
      expect(ChatEmojis.isBigEmojiOnly('123'), isFalse);
      expect(ChatEmojis.isBigEmojiOnly('©®™'), isFalse);
      expect(ChatEmojis.isBigEmojiOnly('❤\uFE0E'), isFalse);
    });
  });
}

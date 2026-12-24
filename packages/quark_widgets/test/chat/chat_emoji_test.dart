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

  group('household emoji (#5366)', () {
    const household = ['grandma_ann', 'our-dog', 'tada'];
    List<String> found(String text) => [
      for (final range in ChatEmojis.householdIn(text, household))
        text.substring(range.start, range.end),
    ];

    test('names are 2 to 32 of a-z, 0-9, _ and -', () {
      for (final name in ['our-dog', 'a1', '_x_', 'a' * 32]) {
        expect(ChatEmojis.isHouseholdName(name), isTrue, reason: name);
      }
      for (final name in ['', 'a', 'a' * 33, 'Our-Dog', 'our dog', 'á1']) {
        expect(ChatEmojis.isHouseholdName(name), isFalse, reason: name);
      }
    });

    test('finds a known name anywhere, twice in a row included', () {
      expect(found('hi :our-dog:, bye'), [':our-dog:']);
      expect(found(':our-dog::our-dog:'), [':our-dog:', ':our-dog:']);
      expect(found('see:our-dog:now'), [':our-dog:']);
      expect(found('at 10:30:our-dog:'), [':our-dog:']);
      expect(found(':Our-Dog:'), [':Our-Dog:']);
    });

    test('leaves unknown names, and a built-in shortcode, alone', () {
      expect(found(':our-cat: :our-dog our-dog:'), isEmpty);
      expect(found(':tada:'), isEmpty);
      expect(ChatEmojis.householdIn(':our-dog:', const []), isEmpty);
    });

    test('counts with Unicode emoji toward the big size', () {
      bool big(String text) =>
          ChatEmojis.isBigEmojiOnly(text, household: household);
      expect(big(':our-dog:'), isTrue);
      expect(big(':our-dog: 🎉 :our-dog:'), isTrue);
      expect(big(':our-dog::our-dog::our-dog: 🎉'), isFalse);
      expect(big('hi :our-dog:'), isFalse);
      expect(big(':our-cat:'), isFalse);
      expect(ChatEmojis.isBigEmojiOnly(':our-dog:'), isFalse);
    });

    test('is suggested by its start and by any part of its name', () {
      List<String> names(String query) => [
        for (final s in ChatEmojis.matching(query, household: household))
          s.shortcode,
      ];
      expect(names('our').first, 'our-dog');
      expect(names('our-').first, 'our-dog');
      expect(names('grandma'), contains('grandma_ann'));
      expect(names('dog'), contains('our-dog'));
      expect(
        ChatEmojis.matching('our-', household: household).first.emoji,
        ':our-dog:',
      );
      // The built-in one, once.
      expect(
        ChatEmojis.matching('tada', household: household).map((s) => s.emoji),
        isNot(contains(':tada:')),
      );
    });

    test('is searched by name', () {
      expect(ChatEmojis.searchHousehold('DOG', household), ['our-dog']);
      expect(ChatEmojis.searchHousehold('', household), [
        'grandma_ann',
        'our-dog',
      ]);
    });
  });
}

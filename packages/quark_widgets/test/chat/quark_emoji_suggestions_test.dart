// cspell:ignore tada thumbsup
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/household_emoji.dart';
import '../support/pump.dart';

/// The emoji whose `:shortcode` matches what is being typed (#4409).
void main() {
  const suggestions = <ChatEmojiSuggestion>[
    (shortcode: 'tada', emoji: '🎉', name: 'party popper'),
    (shortcode: 'thumbsup', emoji: '👍', name: 'thumbs up'),
    (shortcode: 'heart', emoji: '❤️', name: 'red heart'),
  ];

  Color? tintOf(WidgetTester tester, String shortcode) => tester
      .widget<Container>(
        find.descendant(
          of: find.byKey(ValueKey('emoji_suggestion_$shortcode')),
          matching: find.byType(Container),
        ),
      )
      .color;

  testBothViewports('lists each suggestion and picks the one tapped', (
    tester,
    size,
  ) async {
    final picked = <ChatEmojiSuggestion>[];
    await pumpAt(
      tester,
      Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: QuarkEmojiSuggestions(
            suggestions: suggestions,
            onSelect: picked.add,
          ),
        ),
      ),
      size: size,
    );

    for (final s in suggestions) {
      expect(find.text(s.emoji), findsOneWidget);
      expect(find.text(':${s.shortcode}:'), findsOneWidget);
      expect(find.text(s.name), findsOneWidget);
    }
    await expectTapTargetGuidelines(tester);
    await tester.tap(find.byKey(const ValueKey('emoji_suggestion_thumbsup')));
    expect(picked, [suggestions[1]]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('marks only the highlighted row', (tester) async {
    await pumpAt(
      tester,
      QuarkEmojiSuggestions(
        suggestions: suggestions,
        highlighted: 'thumbsup',
        onSelect: (_) {},
      ),
    );

    expect(tintOf(tester, 'thumbsup'), isNotNull);
    expect(tintOf(tester, 'tada'), isNull);
  });

  testBothViewports('takes no space with no suggestions', (tester, size) async {
    await pumpAt(
      tester,
      Center(
        child: QuarkEmojiSuggestions(suggestions: const [], onSelect: (_) {}),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('emoji_suggestions')), findsNothing);
    expect(tester.getSize(find.byType(QuarkEmojiSuggestions)), Size.zero);
  });

  testBothViewports('scrolls past maxHeight and keeps long names on one row', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkEmojiSuggestions(
          suggestions: [
            for (var i = 0; i < 20; i++)
              (
                shortcode: 'emoji_$i',
                emoji: '😀',
                name: 'very long emoji description $i ${'x' * 80}',
              ),
          ],
          onSelect: (_) {},
        ),
      ),
      size: size,
    );

    expect(
      tester.getSize(find.byKey(const ValueKey('emoji_suggestions'))).height,
      240,
    );
    expect(tester.takeException(), isNull);
  });

  testLargeText('survives large text', (tester, size) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkEmojiSuggestions(
          suggestions: suggestions,
          onSelect: (_) {},
        ),
      ),
      size: size,
    );

    expectNoClippedText(tester);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a household emoji shows its picture (#5366)', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkEmojiSuggestions(
        suggestions: ChatEmojis.matching('our-', household: household.keys),
        householdEmoji: household,
        onSelect: (_) {},
      ),
      size: size,
    );
    expect(find.byType(ChatHouseholdEmojiImage), findsOneWidget);
    expect(find.text(':our-dog:'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

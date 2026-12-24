import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/chat_search_entry.dart';
import 'package:quark/widgets/chat/chat_search_results.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart';

/// The saved messages a chat search matched (#2429).
void main() {
  for (final size in const [narrowViewport, wideViewport]) {
    testWidgets('lists who said what and when, and opens one at $size', (
      tester,
    ) async {
      final opened = <int>[];
      setViewport(tester, size);
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: ChatSearchResults(
              results: [
                ChatSearchEntry(
                  id: 9,
                  authorId: 8,
                  sentAt: DateTime(2026, 11, 3, 12),
                  text: 'The dentist is on Tuesday. ' * 20,
                ),
                ChatSearchEntry(
                  id: 4,
                  authorId: null,
                  sentAt: DateTime(2026, 2, 1, 12),
                  text: 'dentist',
                ),
              ],
              nameOf: (id) => 'person $id',
              shownText: (text) => text,
              onOpen: opened.add,
            ),
          ),
        ),
      );

      expect(find.text('person 8 · November 3, 2026'), findsOneWidget);
      expect(find.text('February 1, 2026'), findsOneWidget);
      await expectTapTargetGuidelines(tester);
      await tester.tap(find.byKey(const ValueKey('chat_search_result_4')));
      expect(opened, [4]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('draws the household emoji in a match (#5366)', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: ChatSearchResults(
            results: [
              ChatSearchEntry(
                id: 4,
                authorId: null,
                sentAt: DateTime(2026, 2, 1, 12),
                text: 'walk :our-dog:',
              ),
            ],
            nameOf: (id) => 'person $id',
            shownText: (text) => text,
            onOpen: (_) {},
            householdEmoji: {'our-dog': MemoryImage(Uint8List(1))},
          ),
        ),
      ),
    );
    expect(find.byType(ChatHouseholdEmojiImage), findsOneWidget);
  });
}

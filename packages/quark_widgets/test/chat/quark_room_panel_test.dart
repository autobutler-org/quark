import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _reason =
    "Sam's identity changed. Compare safety numbers to hear them again.";
const _people = [
  ChatRoomPersonItem(id: 'ada', name: 'Ada', isTalking: true),
  ChatRoomPersonItem(id: 'sam', name: 'Sam', unplayableReason: _reason),
  ChatRoomPersonItem(id: 'bob', name: 'Bob'),
];

/// Everyone in a voice room (#5938).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));

  testBothViewports('lists everyone, who talks and who cannot be heard', (
    tester,
    size,
  ) async {
    await pumpInSheet(
      tester,
      const QuarkRoomPanel(people: _people),
      size: size,
    );
    for (final person in _people) {
      expect(find.text(person.name), findsOneWidget);
    }
    expect(key('room_panel_talking_ada'), findsOneWidget);
    expect(key('room_ring_ada'), findsOneWidget);
    expect(find.text('Talking'), findsOneWidget);
    expect(key('room_panel_unplayable_sam'), findsOneWidget);
    expect(find.text(_reason), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('says that a room is no phone', (tester, size) async {
    for (final people in [_people, const <ChatRoomPersonItem>[]]) {
      await pumpInSheet(tester, QuarkRoomPanel(people: people), size: size);
      expect(
        find.descendant(
          of: key('room_panel'),
          matching: find.text(QuarkRoomPanel.noPhoneText),
        ),
        findsOneWidget,
      );
      expect(key('room_panel_no_phone'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('a screen reader hears each person as one item', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, const QuarkRoomPanel(people: _people));
    expect(find.bySemanticsLabel('Ada\nTalking'), findsOneWidget);
    expect(find.bySemanticsLabel('Sam\n$_reason'), findsOneWidget);
    expect(find.bySemanticsLabel('Bob'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('the ring holds still under reduced motion', (tester) async {
    reduceMotion(tester);
    await pumpAt(tester, const QuarkRoomPanel(people: _people));
    expect(key('room_ring_ada'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('loading, an error and an empty room each say so', (
    tester,
  ) async {
    await pumpAt(tester, const QuarkRoomPanel(people: [], isLoading: true));
    expect(key('room_panel_loading'), findsOneWidget);

    await pumpAt(tester, const QuarkRoomPanel(people: [], error: 'No luck.'));
    expect(find.text('No luck.'), findsOneWidget);

    await pumpAt(tester, const QuarkRoomPanel(people: []));
    expect(find.text(QuarkRoomPanel.emptyText), findsOneWidget);

    // A refresh keeps the people on screen.
    await pumpAt(
      tester,
      const QuarkRoomPanel(people: _people, isLoading: true),
    );
    expect(key('room_panel_loading'), findsNothing);
    expect(find.text('Ada'), findsOneWidget);
  });

  testWidgets('everyone but you can be taken out, when you may', (
    tester,
  ) async {
    const people = [
      ..._people,
      ChatRoomPersonItem(id: 'me', name: 'Me', isYou: true),
    ];
    await pumpAt(tester, const QuarkRoomPanel(people: people));
    expect(find.byType(IconButton), findsNothing);

    final removed = <String>[];
    await pumpAt(tester, QuarkRoomPanel(people: people, onRemove: removed.add));
    expect(find.byType(IconButton), findsNWidgets(3));
    expect(key('room_panel_remove_me'), findsNothing);
    expect(find.byTooltip('Remove Ada from voice'), findsOneWidget);
    await tester.tap(key('room_panel_remove_sam'));
    expect(removed, ['sam']);
  });

  testLargeText('holds together', (tester, size) async {
    await pumpInSheet(
      tester,
      QuarkRoomPanel(people: _people, onRemove: (_) {}),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}

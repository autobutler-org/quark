import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Whose an event is (#4835): up to three avatars, then a count.
void main() {
  testWidgets('draws nothing for nobody', (tester) async {
    await pumpAt(tester, const CalendarEventPeople(people: []));
    expect(find.byType(QuarkAvatar), findsNothing);
  });

  testBothViewports('shows two people as two avatars', (tester, size) async {
    await pumpAt(
      tester,
      const Center(child: CalendarEventPeople(people: ['ada', 'sam'])),
      size: size,
    );
    expect(find.byKey(const ValueKey('avatar_ada')), findsOneWidget);
    expect(find.byKey(const ValueKey('avatar_sam')), findsOneWidget);
    expect(find.byKey(const ValueKey('event_people_more')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows three, then counts the rest', (tester, size) async {
    await pumpAt(
      tester,
      const Center(
        child: CalendarEventPeople(people: ['ada', 'sam', 'lee', 'jo', 'max']),
      ),
      size: size,
    );
    expect(find.byType(QuarkAvatar), findsNWidgets(3));
    expect(find.byKey(const ValueKey('avatar_jo')), findsNothing);
    expect(find.text('+2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen reader hears whose it is', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(
      tester,
      const Center(child: CalendarEventPeople(people: ['ada', 'sam'])),
    );
    expect(find.bySemanticsLabel('For ada and sam'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('pictures come from the builder', (tester) async {
    await pumpAt(
      tester,
      Center(
        child: CalendarEventPeople(
          people: const ['ada'],
          avatarBuilder: (context, name, size) =>
              SizedBox.square(key: ValueKey('picture_$name'), dimension: size),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('picture_ada')), findsOneWidget);
    expect(find.byType(QuarkAvatar), findsNothing);
  });

  test('words name who it is for', () {
    expect(CalendarLabels.forPeople(const []), '');
    expect(CalendarLabels.forPeople(const ['Ada']), 'For Ada');
    expect(CalendarLabels.forPeople(const ['Ada', 'Sam']), 'For Ada and Sam');
    expect(
      CalendarLabels.forPeople(const ['Ada', 'Sam', 'Lee']),
      'For Ada, Sam and Lee',
    );
    expect(
      CalendarLabels.forPeople(const ['Ada'], household: true),
      'For everyone',
    );
  });
}

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Settings' calendar colors (#4838): one row per person, names in words,
/// their swatch checked, and a pick called back with whose it is.
void main() {
  const household = [
    CalendarPersonColorItem(username: 'maya', colorIndex: 0, isYou: true),
    CalendarPersonColorItem(username: 'sam', colorIndex: 3),
  ];

  testBothViewports('lists each person with their color checked', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: CalendarPersonColors(people: household, onChanged: (_, _) {}),
      ),
      size: size,
    );
    expect(find.text('maya (you)'), findsOneWidget);
    expect(find.text('sam'), findsOneWidget);
    final sam = find.byKey(const ValueKey('calendar_person_color_sam'));
    expect(
      find.descendant(
        of: find.descendant(
          of: sam,
          matching: find.byKey(const ValueKey('event_color_3')),
        ),
        matching: find.byIcon(QuarkIcons.check),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('holds together at twice the text size', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: const TextScaler.linear(2),
        ),
        child: SingleChildScrollView(
          child: CalendarPersonColors(people: household, onChanged: (_, _) {}),
        ),
      ),
      size: size,
    );
    expect(find.text('maya (you)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a pick calls back with the person and the color', (
    tester,
  ) async {
    final picks = <(String, int)>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: CalendarPersonColors(
          people: household,
          onChanged: (name, index) => picks.add((name, index)),
        ),
      ),
    );
    final swatch = find.descendant(
      of: find.byKey(const ValueKey('calendar_person_color_sam')),
      matching: find.byKey(const ValueKey('event_color_1')),
    );
    await tester.ensureVisible(swatch);
    await tester.tap(swatch);
    expect(picks, [('sam', 1)]);
  });

  testWidgets('shows a loader and an error', (tester) async {
    await pumpAt(
      tester,
      CalendarPersonColors(
        people: const [],
        isLoading: true,
        error: "Couldn't load the calendar colors.",
        onChanged: (_, _) {},
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text("Couldn't load the calendar colors."), findsOneWidget);
  });
}

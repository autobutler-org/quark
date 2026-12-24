import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  final thanksgiving = CalendarHolidayItem(
    date: DateTime(2026, 11, 26),
    title: 'Thanksgiving Day',
    source: 'United States',
  );

  testBothViewports('CalendarHolidayChip renders cleanly and scales text', (
    tester,
    viewport,
  ) async {
    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: CalendarHolidayChip(holiday: thanksgiving, onTap: () {}),
        ),
      ),
      size: viewport,
    );
    expect(find.text('Thanksgiving Day'), findsOneWidget);
    expect(
      find.byKey(ValueKey('calendar_holiday_${thanksgiving.key}')),
      findsOneWidget,
    );
  });

  testWidgets('CalendarHolidayChip announces public holiday and fires onTap', (
    tester,
  ) async {
    var tapped = false;
    await pumpAt(
      tester,
      CalendarHolidayChip(holiday: thanksgiving, onTap: () => tapped = true),
      size: wideViewport,
    );

    final semantics = tester.getSemantics(
      find.byKey(ValueKey('calendar_holiday_${thanksgiving.key}')),
    );
    expect(semantics.label, contains('Thanksgiving Day, public holiday'));
    expect(semantics.label, isNot(contains('all day')));

    await tester.tap(
      find.byKey(ValueKey('calendar_holiday_${thanksgiving.key}')),
    );
    expect(tapped, isTrue);
  });

  testWidgets('CalendarHolidayChip meets 48dp touch target on touch platform', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(
          themeColor: QuarkThemeColor.classic,
        ).copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: CalendarHolidayChip(holiday: thanksgiving, onTap: () {}),
        ),
      ),
    );
    final size = tester.getSize(
      find.byKey(ValueKey('calendar_holiday_${thanksgiving.key}')),
    );
    expect(size.height, greaterThanOrEqualTo(48));
  });
}

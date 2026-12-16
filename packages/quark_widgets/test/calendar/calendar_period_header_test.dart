import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The previous / title / next lead of the calendar's second bar row.
void main() {
  testWidgets('shows the title and moves both ways', (tester) async {
    var previous = 0;
    var next = 0;
    await pumpAt(
      tester,
      CalendarPeriodHeader(
        title: 'September 2026',
        previousTooltip: 'Previous month',
        nextTooltip: 'Next month',
        onPrevious: () => previous++,
        onNext: () => next++,
      ),
    );
    expect(find.text('September 2026'), findsOneWidget);
    expect(find.byTooltip('Previous month'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar_prev')));
    await tester.tap(find.byKey(const ValueKey('calendar_next')));
    await tester.tap(find.byKey(const ValueKey('calendar_next')));
    expect(previous, 1);
    expect(next, 2);
  });

  testWidgets('clips a long title in a narrow row', (tester) async {
    await pumpAt(
      tester,
      SizedBox(
        width: 160,
        child: CalendarPeriodHeader(
          title: 'Wednesday, September 30, 2026',
          onPrevious: () {},
          onNext: () {},
        ),
      ),
      size: narrowViewport,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a plain title is not a button', (tester) async {
    await pumpAt(
      tester,
      CalendarPeriodHeader(
        title: 'September 2026',
        onPrevious: () {},
        onNext: () {},
      ),
    );
    expect(find.byKey(const ValueKey('calendar_jump_to_date')), findsNothing);
    expect(find.byTooltip('Go to a date'), findsNothing);
  });

  testWidgets('the title calls back when tapped', (tester) async {
    var taps = 0;
    await pumpAt(
      tester,
      CalendarPeriodHeader(
        title: 'September 2026',
        onPrevious: () {},
        onNext: () {},
        onTitleTap: () => taps++,
      ),
    );
    expect(find.byTooltip('Go to a date'), findsOneWidget);
    await tester.tap(find.text('September 2026'));
    expect(taps, 1);
  });

  testBothViewports('the title button is a 48dp target and fits', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SizedBox(
        width: 160,
        child: CalendarPeriodHeader(
          title: 'Wednesday, September 30, 2026',
          onPrevious: () {},
          onNext: () {},
          onTitleTap: () {},
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    final button = find.byKey(const ValueKey('calendar_jump_to_date'));
    expect(
      tester.getSize(button).height,
      greaterThanOrEqualTo(kMinInteractiveDimension),
    );
  });
}

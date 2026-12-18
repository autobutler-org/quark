import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _weekDays = [
  ReadingDayItem(key: '2026-12-10', label: 'Thu', minutes: 20),
  ReadingDayItem(key: '2026-12-11', label: 'Fri', minutes: 45),
  ReadingDayItem(key: '2026-12-12', label: 'Sat', minutes: 0),
  ReadingDayItem(key: '2026-12-13', label: 'Sun', minutes: 60),
  ReadingDayItem(key: '2026-12-14', label: 'Mon', minutes: 10),
  ReadingDayItem(key: '2026-12-15', label: 'Tue', minutes: 0),
  ReadingDayItem(key: '2026-12-16', label: 'Wed', minutes: 30, isToday: true),
];

/// Weekly reading bars (#4918): proportional bars from plain Flutter boxes,
/// zero-day baselines, weekly total, token colors, and narrow/wide layouts.
void main() {
  testBothViewports('renders bars, weekday labels, and weekly total cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Padding(
        padding: EdgeInsets.all(16),
        child: QuarkReadingWeekBars(days: _weekDays, totalLabel: '2h 45m'),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('reading_week_bars')), findsOneWidget);
    expect(find.text('This week'), findsOneWidget);
    expect(find.byKey(const ValueKey('reading_week_total')), findsOneWidget);
    expect(find.text('2h 45m'), findsOneWidget);
    for (final day in _weekDays) {
      expect(
        find.byKey(ValueKey('reading_week_bar_${day.key}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('reading_week_bar_fill_${day.key}')),
        findsOneWidget,
      );
      expect(find.text(day.label), findsOneWidget);
    }
    expect(find.text('60m'), findsOneWidget);
    expect(find.text('0m'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('scales bars proportionally and holds large text scale', (
    tester,
    size,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = largeTextScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await pumpAt(
      tester,
      const Padding(
        padding: EdgeInsets.all(16),
        child: QuarkReadingWeekBars(days: _weekDays, totalLabel: '2h 45m'),
      ),
      size: size,
    );

    final peakHeight = tester
        .getSize(find.byKey(const ValueKey('reading_week_bar_fill_2026-12-13')))
        .height;
    final halfHeight = tester
        .getSize(find.byKey(const ValueKey('reading_week_bar_fill_2026-12-16')))
        .height;
    final zeroHeight = tester
        .getSize(find.byKey(const ValueKey('reading_week_bar_fill_2026-12-12')))
        .height;

    expect(peakHeight, greaterThan(halfHeight));
    expect(halfHeight, greaterThan(zeroHeight));
    expect(tester.takeException(), isNull);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: bar fills and card read from QuarkTokens', (
      tester,
    ) async {
      await pumpAt(
        tester,
        const QuarkReadingWeekBars(days: _weekDays, totalLabel: '2h 45m'),
        brightness: brightness,
      );

      final card = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('reading_week_bars')),
      );
      expect((card.decoration as BoxDecoration).color, tokens.card);

      final activeBar = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('reading_week_bar_fill_2026-12-13')),
      );
      expect((activeBar.decoration as BoxDecoration).color, tokens.primary);

      final zeroBar = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('reading_week_bar_fill_2026-12-12')),
      );
      expect((zeroBar.decoration as BoxDecoration).color, tokens.border);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('handles all-zero days without error', (tester) async {
    await pumpAt(
      tester,
      const QuarkReadingWeekBars(
        days: [
          ReadingDayItem(key: '2026-12-15', label: 'Tue', minutes: 0),
          ReadingDayItem(key: '2026-12-16', label: 'Wed', minutes: 0),
        ],
        totalLabel: '0 min',
      ),
    );
    expect(find.text('0 min'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

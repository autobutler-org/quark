import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Reading streak card (#4918): current streak, longest streak, singular/plural
/// copy, token colors, and narrow/wide layouts.
void main() {
  testBothViewports('renders current and longest streaks cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Padding(
        padding: EdgeInsets.all(16),
        child: QuarkReadingStreakTile(currentDays: 5, longestDays: 14),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('reading_streak_tile')), findsOneWidget);
    expect(find.text('Streak'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reading_streak_current')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reading_streak_longest')),
      findsOneWidget,
    );
    expect(find.text('5 days'), findsOneWidget);
    expect(find.text('14 days'), findsOneWidget);
    expect(find.text('In a row'), findsOneWidget);
    expect(find.text('Longest'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('survives large text scale without overflow', (
    tester,
    size,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = largeTextScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await pumpAt(
      tester,
      const Padding(
        padding: EdgeInsets.all(16),
        child: QuarkReadingStreakTile(currentDays: 1, longestDays: 365),
      ),
      size: size,
    );

    expect(find.text('1 day'), findsOneWidget);
    expect(find.text('365 days'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: card reads colors from QuarkTokens', (tester) async {
      await pumpAt(
        tester,
        const QuarkReadingStreakTile(currentDays: 2, longestDays: 7),
        brightness: brightness,
      );

      final card = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('reading_streak_tile')),
      );
      expect((card.decoration as BoxDecoration).color, tokens.card);
      expect(tester.takeException(), isNull);
    });
  }
}

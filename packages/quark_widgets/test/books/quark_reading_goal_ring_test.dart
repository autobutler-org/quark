import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/books/quark_reading_goal_ring/goal_ring_painter.dart';

import '../support/pump.dart';

GoalRingPainter _painter(WidgetTester tester) =>
    tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(QuarkReadingGoalRing),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter!
        as GoalRingPainter;

/// Reading goal ring (#4919): zero, part way, complete, exceeded, smooth fill
/// animation, reduced motion on both MediaQuery and platform signals, large
/// text scale, token colors, and narrow/wide layouts.
void main() {
  testBothViewports('renders zero, part way, and complete fills cleanly', (
    tester,
    size,
  ) async {
    // Zero progress.
    await pumpAt(
      tester,
      const Center(
        child: QuarkReadingGoalRing(completedMinutes: 0, goalMinutes: 30),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('reading_goal_ring')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reading_goal_ring_value')),
      findsOneWidget,
    );
    expect(find.text('0'), findsOneWidget);
    expect(find.text('of 30 min'), findsOneWidget);
    expect(_painter(tester).progress, 0.0);
    expect(tester.takeException(), isNull);

    // Part way (50%).
    await pumpAt(
      tester,
      const Center(
        child: QuarkReadingGoalRing(completedMinutes: 15, goalMinutes: 30),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.text('15'), findsOneWidget);
    expect(find.text('of 30 min'), findsOneWidget);
    expect(_painter(tester).progress, closeTo(0.5, 0.001));
    expect(tester.takeException(), isNull);

    // Complete (100%).
    await pumpAt(
      tester,
      const Center(
        child: QuarkReadingGoalRing(completedMinutes: 30, goalMinutes: 30),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.text('30'), findsOneWidget);
    expect(_painter(tester).progress, closeTo(1.0, 0.001));
    expect(tester.takeException(), isNull);

    // Exceeded goal clamps the arc at 100% while displaying actual minutes.
    await pumpAt(
      tester,
      const Center(
        child: QuarkReadingGoalRing(completedMinutes: 45, goalMinutes: 30),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.text('45'), findsOneWidget);
    expect(_painter(tester).progress, closeTo(1.0, 0.001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('animates smoothly when filling under normal motion', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const Center(
        child: QuarkReadingGoalRing(completedMinutes: 15, goalMinutes: 30),
      ),
    );

    // Starts below target and sweeps up over the fill duration.
    final initial = _painter(tester).progress;
    expect(initial, lessThan(0.5));
    await tester.pump(const Duration(milliseconds: 200));
    final mid = _painter(tester).progress;
    expect(mid, greaterThan(initial));
    expect(mid, lessThan(0.5));

    await tester.pumpAndSettle();
    expect(_painter(tester).progress, closeTo(0.5, 0.001));
  });

  testBothViewports('snaps immediately when MediaQuery disables animations', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Center(
          child: QuarkReadingGoalRing(completedMinutes: 18, goalMinutes: 30),
        ),
      ),
      size: size,
    );

    expect(_painter(tester).progress, closeTo(0.6, 0.001));
    expect(tester.takeException(), isNull);

    await pumpAt(
      tester,
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Center(
          child: QuarkReadingGoalRing(completedMinutes: 30, goalMinutes: 30),
        ),
      ),
      size: size,
    );
    expect(_painter(tester).progress, closeTo(1.0, 0.001));
  });

  testBothViewports('snaps immediately under platform reduce motion', (
    tester,
    size,
  ) async {
    reduceMotion(tester);

    await pumpAt(
      tester,
      const Center(
        child: QuarkReadingGoalRing(completedMinutes: 15, goalMinutes: 30),
      ),
      size: size,
    );

    expect(_painter(tester).progress, closeTo(0.5, 0.001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('finishes sweep immediately if reduce motion turns on mid-fill', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await pumpAt(
      tester,
      const Center(
        child: QuarkReadingGoalRing(completedMinutes: 30, goalMinutes: 30),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(_painter(tester).progress, lessThan(1.0));

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    await tester.pump();
    expect(_painter(tester).progress, closeTo(1.0, 0.001));
  });

  testBothViewports('survives large text scale without overflow', (
    tester,
    size,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = largeTextScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await pumpAt(
      tester,
      const Center(
        child: QuarkReadingGoalRing(completedMinutes: 120, goalMinutes: 180),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.text('120'), findsOneWidget);
    expect(find.text('of 180 min'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: ring reads track, primary, and success tokens', (
      tester,
    ) async {
      await pumpAt(
        tester,
        const Center(
          child: QuarkReadingGoalRing(completedMinutes: 15, goalMinutes: 30),
        ),
        brightness: brightness,
      );
      await tester.pumpAndSettle();

      var painter = _painter(tester);
      expect(painter.trackColor, tokens.border);
      expect(painter.fillColor, tokens.primary);

      await pumpAt(
        tester,
        const Center(
          child: QuarkReadingGoalRing(completedMinutes: 30, goalMinutes: 30),
        ),
        brightness: brightness,
      );
      await tester.pumpAndSettle();

      painter = _painter(tester);
      expect(painter.trackColor, tokens.border);
      expect(painter.fillColor, tokens.success);
    });
  }
}

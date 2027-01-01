import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/books/quark_reading_goal_ring/goal_ring_painter.dart';
import 'package:quark_widgets/src/books/quark_reading_ruler/reading_ruler_painter.dart';

import '../support/pump.dart';

void main() {
  /// Reading goal ring (#4919): zero, part way, complete, exceeded, smooth fill
  /// animation, reduced motion on both MediaQuery and platform signals, large
  /// text scale, token colors, and narrow/wide layouts.
  group('QuarkReadingGoalRing', () {
    GoalRingPainter goalRingPainter(WidgetTester tester) =>
        tester
                .widget<CustomPaint>(
                  find.descendant(
                    of: find.byType(QuarkReadingGoalRing),
                    matching: find.byType(CustomPaint),
                  ),
                )
                .painter!
            as GoalRingPainter;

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
      expect(goalRingPainter(tester).progress, 0.0);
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
      expect(goalRingPainter(tester).progress, closeTo(0.5, 0.001));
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
      expect(goalRingPainter(tester).progress, closeTo(1.0, 0.001));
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
      expect(goalRingPainter(tester).progress, closeTo(1.0, 0.001));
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
      final initial = goalRingPainter(tester).progress;
      expect(initial, lessThan(0.5));
      await tester.pump(const Duration(milliseconds: 200));
      final mid = goalRingPainter(tester).progress;
      expect(mid, greaterThan(initial));
      expect(mid, lessThan(0.5));

      await tester.pumpAndSettle();
      expect(goalRingPainter(tester).progress, closeTo(0.5, 0.001));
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

      expect(goalRingPainter(tester).progress, closeTo(0.6, 0.001));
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
      expect(goalRingPainter(tester).progress, closeTo(1.0, 0.001));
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

      expect(goalRingPainter(tester).progress, closeTo(0.5, 0.001));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'finishes sweep immediately if reduce motion turns on mid-fill',
      (tester) async {
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );

        await pumpAt(
          tester,
          const Center(
            child: QuarkReadingGoalRing(completedMinutes: 30, goalMinutes: 30),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(goalRingPainter(tester).progress, lessThan(1.0));

        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(reduceMotion: true);
        await tester.pump();
        expect(goalRingPainter(tester).progress, closeTo(1.0, 0.001));
      },
    );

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

        var painter = goalRingPainter(tester);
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

        painter = goalRingPainter(tester);
        expect(painter.trackColor, tokens.border);
        expect(painter.fillColor, tokens.success);
      });
    }
  });

  /// Reading streak card (#4918): current streak, longest streak, singular/plural
  /// copy, token colors, and narrow/wide layouts.
  group('QuarkReadingStreakTile', () {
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
  });

  /// Weekly reading bars (#4918): proportional bars from plain Flutter boxes,
  /// zero-day baselines, weekly total, token colors, and narrow/wide layouts.
  group('QuarkReadingWeekBars', () {
    const weekDays = [
      ReadingDayItem(key: '2026-12-10', label: 'Thu', minutes: 20),
      ReadingDayItem(key: '2026-12-11', label: 'Fri', minutes: 45),
      ReadingDayItem(key: '2026-12-12', label: 'Sat', minutes: 0),
      ReadingDayItem(key: '2026-12-13', label: 'Sun', minutes: 60),
      ReadingDayItem(key: '2026-12-14', label: 'Mon', minutes: 10),
      ReadingDayItem(key: '2026-12-15', label: 'Tue', minutes: 0),
      ReadingDayItem(
        key: '2026-12-16',
        label: 'Wed',
        minutes: 30,
        isToday: true,
      ),
    ];

    testBothViewports(
      'renders bars, weekday labels, and weekly total cleanly',
      (tester, size) async {
        await pumpAt(
          tester,
          const Padding(
            padding: EdgeInsets.all(16),
            child: QuarkReadingWeekBars(days: weekDays, totalLabel: '2h 45m'),
          ),
          size: size,
        );

        expect(find.byKey(const ValueKey('reading_week_bars')), findsOneWidget);
        expect(find.text('This week'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('reading_week_total')),
          findsOneWidget,
        );
        expect(find.text('2h 45m'), findsOneWidget);
        for (final day in weekDays) {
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
      },
    );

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
          child: QuarkReadingWeekBars(days: weekDays, totalLabel: '2h 45m'),
        ),
        size: size,
      );

      final peakHeight = tester
          .getSize(
            find.byKey(const ValueKey('reading_week_bar_fill_2026-12-13')),
          )
          .height;
      final halfHeight = tester
          .getSize(
            find.byKey(const ValueKey('reading_week_bar_fill_2026-12-16')),
          )
          .height;
      final zeroHeight = tester
          .getSize(
            find.byKey(const ValueKey('reading_week_bar_fill_2026-12-12')),
          )
          .height;

      expect(peakHeight, greaterThan(halfHeight));
      expect(halfHeight, greaterThan(zeroHeight));
      expect(tester.takeException(), isNull);
    });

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

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: active and zero bars take token colors', (
        tester,
      ) async {
        await pumpAt(
          tester,
          const QuarkReadingWeekBars(days: weekDays, totalLabel: '2h 45m'),
          brightness: brightness,
        );
        final activeBar = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('reading_week_bar_fill_2026-12-13')),
        );
        final zeroBar = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('reading_week_bar_fill_2026-12-12')),
        );
        expect((activeBar.decoration as BoxDecoration).color, tokens.primary);
        expect((zeroBar.decoration as BoxDecoration).color, tokens.border);
      });
    }
  });

  /// A reading ruler (#4913): snaps to rendered line positions at 1, 2, or 3
  /// lines, paints tinted or dimmed styles from the reader palette, moves via
  /// drag, edge arrow buttons, and paged forward taps (turning the page from the
  /// bottom), stays fixed while scrolling, and jumps instantly under reduced
  /// motion.
  group('QuarkReadingRuler', () {
    const rulerSentence =
        'Call me Ishmael. Some years ago, never mind how long precisely, having '
        'little or no money in my purse, and nothing particular to interest me on '
        'shore, I thought I would sail about a little and see the watery part of '
        'the world. ';

    List<QuarkDocumentBlock> chapterBlocks(int chapter, {int count = 20}) => [
      QuarkDocumentHeading(
        level: 1,
        runs: [QuarkDocumentRun(text: 'Chapter ${chapter + 1}')],
        characters: 9,
      ),
      for (var n = 1; n < count; n++)
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'C$chapter P$n. ${rulerSentence * 2}')],
          characters: 'C$chapter P$n. ${rulerSentence * 2}'.length,
        ),
    ];

    const sampleLines = [
      ReadingRulerLine(top: 24, bottom: 56),
      ReadingRulerLine(top: 56, bottom: 88),
      ReadingRulerLine(top: 88, bottom: 120),
      ReadingRulerLine(top: 120, bottom: 152),
      ReadingRulerLine(top: 152, bottom: 184),
      ReadingRulerLine(top: 184, bottom: 216),
    ];

    final overlay = find.byKey(const ValueKey('reading_ruler_overlay'));
    final band = find.byKey(const ValueKey('reading_ruler_band'));
    final upButton = find.byKey(const ValueKey('reading_ruler_up'));
    final downButton = find.byKey(const ValueKey('reading_ruler_down'));

    testWidgets('renders nothing when disabled or when lines are empty', (
      tester,
    ) async {
      await pumpAt(
        tester,
        QuarkReadingRuler(
          lines: sampleLines,
          activeLine: 0,
          settings: ReadingRulerSettings.off,
          onLineChanged: (_) {},
        ),
      );
      expect(band, findsNothing);
      expect(overlay, findsNothing);

      await pumpAt(
        tester,
        QuarkReadingRuler(
          lines: const [],
          activeLine: 0,
          settings: const ReadingRulerSettings(enabled: true),
          onLineChanged: (_) {},
        ),
      );
      expect(band, findsNothing);
    });

    testBothViewports('snaps band height to 1, 2, and 3 rendered lines', (
      tester,
      size,
    ) async {
      for (final count in [1, 2, 3]) {
        await pumpAt(
          tester,
          QuarkReadingRuler(
            lines: sampleLines,
            activeLine: 1,
            settings: ReadingRulerSettings(enabled: true, lines: count),
            onLineChanged: (_) {},
          ),
          size: size,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final rect = tester.getRect(band);
        expect(rect.top, closeTo(sampleLines[1].top, 0.5));
        expect(rect.bottom, closeTo(sampleLines[1 + count - 1].bottom, 0.5));
        expect(rect.height, closeTo(32.0 * count, 0.5));
        expect(rect.width, closeTo(size.width, 0.5));
      }
    });

    testBothViewports('meets tap target guidelines and tooltips on arrows', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        Padding(
          padding: const EdgeInsets.all(8),
          child: QuarkReadingRuler(
            lines: sampleLines,
            activeLine: 2,
            settings: const ReadingRulerSettings(enabled: true),
            onLineChanged: (_) {},
          ),
        ),
        size: size,
      );
      for (final button in tester.widgetList<IconButton>(
        find.byType(IconButton),
      )) {
        expect(button.tooltip, isNotNull);
      }
      await expectTapTargetGuidelines(tester);
    });

    testWidgets('arrow buttons step up and down and call onReachedEnd', (
      tester,
    ) async {
      final moved = <int>[];
      var ended = 0;
      await pumpAt(
        tester,
        QuarkReadingRuler(
          lines: sampleLines,
          activeLine: 0,
          settings: const ReadingRulerSettings(enabled: true),
          onLineChanged: moved.add,
          onReachedEnd: () => ended++,
          canAdvanceBeyondEnd: true,
        ),
      );
      expect(tester.widget<IconButton>(upButton).onPressed, isNull);
      await tester.tap(downButton);
      await tester.pump();
      expect(moved, [1]);

      // At the last line, down calls onReachedEnd when canAdvanceBeyondEnd.
      await pumpAt(
        tester,
        QuarkReadingRuler(
          lines: sampleLines,
          activeLine: sampleLines.length - 1,
          settings: const ReadingRulerSettings(enabled: true),
          onLineChanged: moved.add,
          onReachedEnd: () => ended++,
          canAdvanceBeyondEnd: true,
        ),
      );
      await tester.tap(downButton);
      await tester.pump();
      expect(ended, 1);

      await tester.tap(upButton);
      await tester.pump();
      expect(moved, [1, sampleLines.length - 2]);

      // Without canAdvanceBeyondEnd, down is disabled on the last line.
      await pumpAt(
        tester,
        QuarkReadingRuler(
          lines: sampleLines,
          activeLine: sampleLines.length - 1,
          settings: const ReadingRulerSettings(enabled: true),
          onLineChanged: moved.add,
        ),
      );
      expect(tester.widget<IconButton>(downButton).onPressed, isNull);
    });

    testBothViewports('dragging the band snaps to the nearest line', (
      tester,
      size,
    ) async {
      final moved = <int>[];
      await pumpAt(
        tester,
        QuarkReadingRuler(
          lines: sampleLines,
          activeLine: 0,
          settings: const ReadingRulerSettings(enabled: true),
          onLineChanged: moved.add,
        ),
        size: size,
      );
      // Drag down ~96px (3 lines of 32px each): line 0 -> line 3.
      await tester.drag(band, const Offset(0, 96));
      await tester.pumpAndSettle();
      expect(moved, [3]);
    });

    testWidgets('renders tinted and dimmed styles with palette colors', (
      tester,
    ) async {
      final sepia = QuarkReaderPalettes.standard.sepia;
      for (final style in ReadingRulerStyle.values) {
        await pumpAt(
          tester,
          QuarkReadingRuler(
            lines: sampleLines,
            activeLine: 1,
            palette: sepia,
            settings: ReadingRulerSettings(
              enabled: true,
              style: style,
              color: ReadingRulerColor.green,
              strength: ReadingRulerStrength.strong,
            ),
            onLineChanged: (_) {},
          ),
        );
        final paint = tester.widget<CustomPaint>(overlay);
        final painter = paint.painter! as ReadingRulerPainter;
        expect(painter.style, style);
        expect(
          painter.bandColor,
          sepia.rulerBandColor(
            ReadingRulerColor.green,
            ReadingRulerStrength.strong,
          ),
        );
        expect(
          painter.dimScrimColor,
          sepia.rulerDimScrimColor(
            ReadingRulerColor.green,
            ReadingRulerStrength.strong,
          ),
        );
      }
    });

    testWidgets('moving is instant under MediaQuery disableAnimations', (
      tester,
    ) async {
      Widget build(int line, {required bool disableAnimations}) => MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: QuarkReadingRuler(
          lines: sampleLines,
          activeLine: line,
          settings: const ReadingRulerSettings(enabled: true),
          onLineChanged: (_) {},
        ),
      );

      // With animations enabled, moving takes time across frames.
      await pumpAt(tester, build(0, disableAnimations: false));
      await pumpAt(tester, build(4, disableAnimations: false));
      final animatedTop = tester.getRect(band).top;
      expect(animatedTop, lessThan(sampleLines[4].top));
      await tester.pumpAndSettle();
      expect(tester.getRect(band).top, closeTo(sampleLines[4].top, 0.5));

      // With disableAnimations on, the band lands on line 4 on the first pump.
      await pumpAt(tester, build(0, disableAnimations: true));
      await pumpAt(tester, build(4, disableAnimations: true));
      expect(tester.getRect(band).top, closeTo(sampleLines[4].top, 0.5));
    });

    testWidgets('moving is instant under platform reduceMotion (iOS)', (
      tester,
    ) async {
      reduceMotion(tester);
      await pumpAt(
        tester,
        QuarkReadingRuler(
          lines: sampleLines,
          activeLine: 0,
          settings: const ReadingRulerSettings(enabled: true),
          onLineChanged: (_) {},
        ),
      );
      await pumpAt(
        tester,
        QuarkReadingRuler(
          lines: sampleLines,
          activeLine: 4,
          settings: const ReadingRulerSettings(enabled: true),
          onLineChanged: (_) {},
        ),
      );
      expect(tester.getRect(band).top, closeTo(sampleLines[4].top, 0.5));
    });

    group('QuarkBookView integration', () {
      testBothViewports(
        'snaps to rendered lines, advances via forward tap, and turns the page '
        'from the bottom',
        (tester, size) async {
          final locators = <BookLocator>[];
          var centerTaps = 0;
          final chapters = [
            for (var c = 0; c < 2; c++) BookChapterLoaded(chapterBlocks(c)),
          ];
          await pumpAt(
            tester,
            QuarkBookTapRegion(
              onCenterTap: () => centerTaps++,
              child: QuarkBookView(
                chapterCount: chapters.length,
                chapterBuilder: (i) => chapters[i],
                readingRuler: const ReadingRulerSettings(
                  enabled: true,
                  lines: 2,
                  style: ReadingRulerStyle.tinted,
                ),
                onLocatorChanged: locators.add,
              ),
            ),
            size: size,
          );
          await tester.pumpAndSettle();

          expect(band, findsOneWidget);
          final firstBand = tester.getRect(band);
          expect(firstBand.height, greaterThan(40));
          expect(locators, isEmpty);

          // Center tap toggles bars without moving the ruler or turning the page.
          await tester.tapAt(Offset(size.width * 0.5, size.height * 0.5));
          await tester.pumpAndSettle();
          expect(centerTaps, 1);
          expect(tester.getRect(band), firstBand);
          expect(locators, isEmpty);

          // Forward tap (right third, away from the arrow buttons) steps the
          // ruler down one line without turning the page yet.
          final forwardTap = Offset(size.width * 0.72, size.height * 0.5);
          await tester.tapAt(forwardTap);
          await tester.pumpAndSettle();
          final steppedBand = tester.getRect(band);
          expect(steppedBand.top, greaterThan(firstBand.top));
          expect(locators, isEmpty);

          // Keep tapping forward until the ruler reaches the bottom and turns the
          // page, resetting back to the top line of the next page.
          var taps = 0;
          while (locators.isEmpty && taps < 120) {
            await tester.tapAt(forwardTap);
            await tester.pumpAndSettle();
            taps++;
          }
          expect(
            locators,
            isNotEmpty,
            reason: 'forward taps should turn the page after the bottom line',
          );
          final nextPageBand = tester.getRect(band);
          expect(nextPageBand.top, lessThanOrEqualTo(firstBand.top + 20));
          expect(tester.takeException(), isNull);
        },
      );

      testBothViewports(
        'keeps its line-count height and re-snaps across a text-size change',
        (tester, size) async {
          final paragraphs = [
            for (var n = 1; n <= 12; n++)
              QuarkDocumentParagraph(
                runs: [QuarkDocumentRun(text: 'P$n. ${rulerSentence * 3}')],
                characters: 'P$n. ${rulerSentence * 3}'.length,
              ),
          ];
          final chapters = [BookChapterLoaded(paragraphs)];
          Widget viewFor(double fontSize) => QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (i) => chapters[i],
            style: BookReaderStyle(fontSize: fontSize),
            readingRuler: const ReadingRulerSettings(
              enabled: true,
              lines: 2,
              style: ReadingRulerStyle.dimmed,
            ),
          );

          await pumpAt(tester, viewFor(16), size: size);
          await tester.pumpAndSettle();
          final smallHeight = tester.getRect(band).height;

          await pumpAt(tester, viewFor(34), size: size);
          await tester.pumpAndSettle();
          final largeHeight = tester.getRect(band).height;

          // 2 lines at 34px (height 1.6 -> ~108.8px) must scale proportionally
          // from 2 lines at 16px (~51.2px), keeping the 2-line height.
          expect(largeHeight / smallHeight, closeTo(34 / 16, 0.15));
          expect(tester.takeException(), isNull);
        },
      );

      testBothViewports(
        'stays at a fixed height on screen while text scrolls underneath in '
        'scrolling mode',
        (tester, size) async {
          final chapters = [BookChapterLoaded(chapterBlocks(0, count: 30))];
          await pumpAt(
            tester,
            QuarkBookView(
              mode: BookReadingMode.scrolling,
              chapterCount: 1,
              chapterBuilder: (i) => chapters[i],
              readingRuler: const ReadingRulerSettings(
                enabled: true,
                lines: 2,
                style: ReadingRulerStyle.tinted,
              ),
            ),
            size: size,
          );
          await tester.pumpAndSettle();

          final beforeBand = tester.getRect(band);
          final scrollable = find.byType(Scrollable).first;
          // Drag outside the band to scroll the book underneath it.
          final scrollStart = Offset(size.width * 0.5, size.height * 0.8);
          await tester.dragFrom(scrollStart, const Offset(0, -240));
          await tester.pumpAndSettle();

          final scrollState = tester.state<ScrollableState>(scrollable);
          expect(scrollState.position.pixels, greaterThan(50));
          expect(tester.getRect(band), beforeBand);
          expect(tester.takeException(), isNull);
        },
      );
    });
  });
}

// cspell:ignore OEBPS

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// The reading progress footer (#4851): renders each progress choice cleanly
  /// at narrow and wide viewports, never overflows on a phone with the longest
  /// label, cycles via [QuarkBookFooter.onTap], and takes colors from tokens.
  group('QuarkBookFooter', () {
    final fixedClock = DateTime(2026, 12, 17, 21, 42);

    Widget footerFor(
      BookProgressDisplay display, {
      int? currentPage = 87,
      int? totalPages = 412,
      double? progress = 0.21,
      Duration? chapterTimeLeft = const Duration(minutes: 6),
      Duration? bookTimeLeft = const Duration(hours: 2, minutes: 14),
      DateTime? now,
      VoidCallback? onTap,
    }) => Align(
      alignment: Alignment.bottomCenter,
      child: QuarkBookFooter(
        display: display,
        currentPage: currentPage,
        totalPages: totalPages,
        progress: progress,
        chapterTimeLeft: chapterTimeLeft,
        bookTimeLeft: bookTimeLeft,
        now: now ?? fixedClock,
        onTap: onTap,
      ),
    );

    final cases = <(BookProgressDisplay, String?)>[
      (BookProgressDisplay.page, 'Page 87 of 412'),
      (BookProgressDisplay.percent, '21%'),
      (BookProgressDisplay.chapterTimeLeft, '6 min left in chapter'),
      (BookProgressDisplay.bookTimeLeft, '2 hr 14 min left in book'),
      (BookProgressDisplay.clock, '9:42 PM'),
      (BookProgressDisplay.none, null),
    ];

    for (final (display, expected) in cases) {
      testBothViewports('renders ${display.name} cleanly', (
        tester,
        size,
      ) async {
        await pumpAt(tester, footerFor(display, onTap: () {}), size: size);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('book_footer')), findsOneWidget);
        if (expected == null) {
          expect(find.byKey(const ValueKey('book_footer_text')), findsNothing);
        } else {
          expect(find.text(expected), findsOneWidget);
          final text = tester.widget<Text>(
            find.byKey(const ValueKey('book_footer_text')),
          );
          expect(text.maxLines, 1);
          expect(text.overflow, TextOverflow.ellipsis);
        }
      });
    }

    testBothViewports('never overflows on a phone with the longest label', (
      tester,
      size,
    ) async {
      for (final widget in [
        footerFor(
          BookProgressDisplay.chapterTimeLeft,
          chapterTimeLeft: const Duration(hours: 999, minutes: 59),
          onTap: () {},
        ),
        footerFor(
          BookProgressDisplay.bookTimeLeft,
          bookTimeLeft: const Duration(hours: 999, minutes: 59),
          onTap: () {},
        ),
        footerFor(
          BookProgressDisplay.page,
          currentPage: 999999,
          totalPages: 999999,
          onTap: () {},
        ),
      ]) {
        await pumpAt(tester, widget, size: size);
        expect(tester.takeException(), isNull);
        expectNoClippedText(tester);
      }
    });

    testTextScales('holds together at large text scales', (tester, size) async {
      await pumpAt(
        tester,
        Padding(
          padding: const EdgeInsets.all(24),
          child: QuarkBookFooter(
            display: BookProgressDisplay.bookTimeLeft,
            bookTimeLeft: const Duration(hours: 123, minutes: 45),
            onTap: () {},
          ),
        ),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });

    testWidgets('tapping the footer fires onTap once per tap, including none', (
      tester,
    ) async {
      final events = <BookProgressDisplay>[];
      var current = BookProgressDisplay.page;

      await pumpAt(
        tester,
        StatefulBuilder(
          builder: (context, setState) => footerFor(
            current,
            onTap: () {
              setState(() => current = current.next);
              events.add(current);
            },
          ),
        ),
      );

      final footer = find.byKey(const ValueKey('book_footer'));
      for (var i = 0; i < BookProgressDisplay.values.length; i++) {
        await tester.tap(footer);
        await tester.pump();
      }

      expect(events, [
        BookProgressDisplay.percent,
        BookProgressDisplay.chapterTimeLeft,
        BookProgressDisplay.bookTimeLeft,
        BookProgressDisplay.clock,
        BookProgressDisplay.none,
        BookProgressDisplay.page,
      ]);
    });

    testWidgets('honors 24-hour clock format when MediaQuery requests it', (
      tester,
    ) async {
      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(alwaysUse24HourFormat: true),
          child: footerFor(
            BookProgressDisplay.clock,
            now: DateTime(2026, 12, 17, 21, 5),
          ),
        ),
      );
      expect(find.text('21:05'), findsOneWidget);
    });

    testBothViewports('meets tap target guidelines when interactive', (
      tester,
      size,
    ) async {
      for (final display in [
        BookProgressDisplay.page,
        BookProgressDisplay.none,
      ]) {
        await pumpAt(
          tester,
          Center(
            child: QuarkBookFooter(
              display: display,
              currentPage: 12,
              totalPages: 100,
              onTap: () {},
            ),
          ),
          size: size,
        );
        await expectTapTargetGuidelines(tester);
      }
    });

    test(
      'formatTimeLeft handles sub-minute, minutes, whole hours, and mixed',
      () {
        expect(
          QuarkBookFooter.formatTimeLeft(Duration.zero, 'chapter'),
          '< 1 min left in chapter',
        );
        expect(
          QuarkBookFooter.formatTimeLeft(
            const Duration(seconds: 25),
            'chapter',
          ),
          '< 1 min left in chapter',
        );
        expect(
          QuarkBookFooter.formatTimeLeft(const Duration(minutes: 1), 'chapter'),
          '1 min left in chapter',
        );
        expect(
          QuarkBookFooter.formatTimeLeft(const Duration(minutes: 6), 'chapter'),
          '6 min left in chapter',
        );
        expect(
          QuarkBookFooter.formatTimeLeft(const Duration(hours: 2), 'book'),
          '2 hr left in book',
        );
        expect(
          QuarkBookFooter.formatTimeLeft(
            const Duration(hours: 2, minutes: 14),
            'book',
          ),
          '2 hr 14 min left in book',
        );
      },
    );
  });

  /// The scrubber across a book (#4846): its label, a drag that only moves on
  /// release, a tap on the track, and the chapter buttons that make dragging
  /// optional.
  group('QuarkBookScrubber', () {
    late List<double> seeks;
    late List<int> chapters;

    setUp(() {
      seeks = [];
      chapters = [];
    });

    Widget scrubber({double progress = 0.43}) => Align(
      alignment: Alignment.bottomCenter,
      child: QuarkBookScrubber(
        progress: progress,
        chapterStarts: const [0, 0.25, 0.5, 0.75],
        chapterNames: const [
          'Chapter 1',
          'Chapter 2',
          'Chapter 3',
          'Chapter 4',
        ],
        onSeek: seeks.add,
        onChapterSelected: chapters.add,
      ),
    );

    final track = find.byKey(const ValueKey('book_scrubber'));
    final label = find.byKey(const ValueKey('book_scrubber_label'));
    final previous = find.byKey(const ValueKey('book_scrubber_previous'));
    final next = find.byKey(const ValueKey('book_scrubber_next'));

    String labelText(WidgetTester tester) => tester.widget<Text>(label).data!;

    testBothViewports('names the chapter and how far through the book', (
      tester,
      size,
    ) async {
      await pumpAt(tester, scrubber(), size: size);
      expect(labelText(tester), 'Chapter 2 · 43%');
      expect(tester.takeException(), isNull);
    });

    testBothViewports('dragging moves the label, and only letting go seeks', (
      tester,
      size,
    ) async {
      await pumpAt(tester, scrubber(progress: 0), size: size);
      final rect = tester.getRect(track);
      final gesture = await tester.startGesture(
        rect.centerLeft + const Offset(20, 0),
      );
      await gesture.moveBy(const Offset(30, 0));
      await gesture.moveTo(rect.center + const Offset(10, 0));
      await tester.pump();
      expect(labelText(tester), startsWith('Chapter 3 · '));
      expect(seeks, isEmpty, reason: 'looking ahead moves nothing');
      // The label follows the thumb.
      expect(
        tester.getCenter(label).dx,
        closeTo(rect.center.dx, rect.width / 4),
      );

      await gesture.up();
      await tester.pump();
      expect(seeks, hasLength(1));
      expect(seeks.single, closeTo(0.5, 0.05));
    });

    testBothViewports('a tap on the track seeks there', (tester, size) async {
      await pumpAt(tester, scrubber(), size: size);
      final rect = tester.getRect(track);
      await tester.tapAt(rect.centerRight - const Offset(16, 0));
      expect(seeks.single, closeTo(1, 0.01));
    });

    testWidgets('the buttons go to the chapter before and after', (
      tester,
    ) async {
      await pumpAt(tester, scrubber(), size: narrowViewport);
      await tester.tap(previous);
      await tester.tap(next);
      expect(chapters, [0, 2]);
    });

    testWidgets('no previous chapter at the start, no next at the end', (
      tester,
    ) async {
      await pumpAt(tester, scrubber(progress: 0), size: narrowViewport);
      expect(tester.widget<IconButton>(previous).onPressed, isNull);
      await pumpAt(tester, scrubber(progress: 1), size: narrowViewport);
      expect(tester.widget<IconButton>(next).onPressed, isNull);
      expect(tester.widget<IconButton>(previous).onPressed, isNotNull);
    });

    testWidgets('a screen reader steps chapter by chapter', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpAt(tester, scrubber(), size: narrowViewport);
      expect(
        tester.getSemantics(track),
        matchesSemantics(
          isSlider: true,
          label: 'Place in the book',
          value: 'Chapter 2 · 43%',
          increasedValue: 'Chapter 3',
          decreasedValue: 'Chapter 1',
          hasIncreaseAction: true,
          hasDecreaseAction: true,
        ),
      );
      semantics.dispose();
    });

    testWidgets('a PDF steps page by page, with no tick per page', (
      tester,
    ) async {
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkBookScrubber(
            progress: 0.5,
            chapterStarts: const [0, 0.25, 0.5, 0.75],
            chapterNames: const ['Page 1', 'Page 2', 'Page 3', 'Page 4'],
            onSeek: seeks.add,
            onChapterSelected: chapters.add,
            stepNoun: 'page',
            showTicks: false,
          ),
        ),
        size: narrowViewport,
      );
      expect(tester.widget<IconButton>(previous).tooltip, 'Previous page');
      expect(tester.widget<IconButton>(next).tooltip, 'Next page');
      expect(labelText(tester), 'Page 3 · 50%');
      await tester.tap(next);
      expect(chapters, [3]);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, scrubber(), size: size);
      await expectTapTargetGuidelines(tester);
    });
  });

  /// The way back after a jump in a book (#4846): its label, going back, and
  /// dismissing it.
  group('QuarkBookBackChip', () {
    late List<String> events;

    setUp(() => events = []);

    Widget chip({String label = 'Back to Chapter 3'}) => Center(
      child: QuarkBookBackChip(
        label: label,
        onBack: () => events.add('back'),
        onDismiss: () => events.add('dismiss'),
      ),
    );

    testBothViewports('fits a long label on one line without overflow', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        chip(label: 'Back to ${'The Longest Chapter Name ' * 6}'),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(QuarkBookBackChip)).width,
        lessThanOrEqualTo(size.width),
      );
    });

    testWidgets('tapping the label goes back; the cross dismisses', (
      tester,
    ) async {
      await pumpAt(tester, chip(), size: narrowViewport);
      expect(find.text('Back to Chapter 3'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('book_back')));
      await tester.tap(find.byKey(const ValueKey('book_back_dismiss')));
      expect(events, ['back', 'dismiss']);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, chip(), size: size);
      await expectTapTargetGuidelines(tester);
    });

    testWidgets('announces the way back as a labeled button', (tester) async {
      final semantics = tester.ensureSemantics();

      await pumpAt(tester, chip(), size: narrowViewport);
      expect(
        tester.getSemantics(find.byKey(const ValueKey('book_back'))),
        matchesSemantics(
          isButton: true,
          isFocusable: true,
          hasFocusAction: true,
          label: 'Back to Chapter 3',
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(find.byKey(const ValueKey('book_back_dismiss'))),
        matchesSemantics(
          isButton: true,
          tooltip: 'Dismiss',
          hasTapAction: true,
          isEnabled: true,
          hasEnabledState: true,
          isFocusable: true,
          hasFocusAction: true,
        ),
      );
      semantics.dispose();
    });
  });

  /// The middle-third tap that shows and hides a reader's bars: where it
  /// counts, what is not a tap, and that the book's own text selection under
  /// it does not swallow it.
  group('QuarkBookTapRegion', () {
    late int taps;

    setUp(() => taps = 0);

    Widget region({Widget? child}) => QuarkBookTapRegion(
      onCenterTap: () => taps++,
      child: child ?? const SizedBox.expand(key: ValueKey('page')),
    );

    testBothViewports('counts a tap in the middle third only', (
      tester,
      size,
    ) async {
      await pumpAt(tester, region(), size: size);
      final rect = tester.getRect(find.byKey(const ValueKey('page')));

      await tester.tapAt(rect.center);
      expect(taps, 1);
      await tester.tapAt(Offset(rect.left + rect.width / 6, rect.center.dy));
      await tester.tapAt(Offset(rect.right - rect.width / 6, rect.center.dy));
      expect(taps, 1, reason: 'the side thirds are for turning pages');
    });

    testWidgets('a drag, a long press and a second finger are not taps', (
      tester,
    ) async {
      await pumpAt(tester, region());
      final center = tester.getCenter(find.byKey(const ValueKey('page')));

      await tester.dragFrom(center, const Offset(0, -120));
      await tester.longPressAt(center);
      final first = await tester.startGesture(center);
      final second = await tester.startGesture(center + const Offset(40, 0));
      await second.up();
      await first.up();
      expect(taps, 0);
    });

    testWidgets('a secondary mouse button is not a tap', (tester) async {
      await pumpAt(tester, region());
      final center = tester.getCenter(find.byKey(const ValueKey('page')));
      await tester.tapAt(
        center,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      expect(taps, 0);
    });

    testWidgets('a tap over a book still counts', (tester) async {
      const blocks = [
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'Call me Ishmael.')],
          characters: 16,
        ),
      ];
      await pumpAt(
        tester,
        region(
          child: QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => const BookChapterLoaded(blocks),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(find.byType(QuarkBookView)));
      await tester.pumpAndSettle();
      expect(taps, 1);
    });

    testWidgets(
      'tapping a link or ignored picture does not count as center tap',
      (tester) async {
        var imageTaps = 0;
        const blocks = [
          QuarkDocumentImage(
            part: 'OEBPS/whale.png',
            alt: 'A whale',
            width: 400,
            height: 300,
          ),
        ];
        await pumpAt(
          tester,
          region(
            child: QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => const BookChapterLoaded(blocks),
              onImageTap: (_) => imageTaps++,
              imageBuilder: (_, _) => const ColoredBox(color: Colors.grey),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('book_block_0_0')));
        await tester.pumpAndSettle();
        expect(imageTaps, 1);
        expect(taps, 0);
      },
    );

    testBothViewports('onTap reports a tap anywhere in the region', (
      tester,
      size,
    ) async {
      var anyTaps = 0;
      await pumpAt(
        tester,
        QuarkBookTapRegion(
          onCenterTap: () => taps++,
          onTap: () => anyTaps++,
          child: const SizedBox.expand(key: ValueKey('page')),
        ),
        size: size,
      );
      final rect = tester.getRect(find.byKey(const ValueKey('page')));

      await tester.tapAt(Offset(rect.left + rect.width / 6, rect.center.dy));
      await tester.tapAt(rect.center);
      await tester.tapAt(Offset(rect.right - rect.width / 6, rect.center.dy));
      expect(anyTaps, 3);
      expect(taps, 0, reason: 'onTap takes precedence over onCenterTap');
    });
  });

  /// Thin countdown progress line for paged auto-advance (#4915): renders cleanly
  /// at both viewports, clamps progress to [0, 1], and takes its track and fill
  /// colors from [QuarkTokens] in running and paused states.
  group('QuarkBookCountdownLine', () {
    testBothViewports('lays out cleanly across progress values', (
      tester,
      size,
    ) async {
      for (final value in [-0.2, 0.0, 0.45, 1.0, 1.5]) {
        await pumpAt(
          tester,
          Align(
            alignment: Alignment.bottomCenter,
            child: QuarkBookCountdownLine(progress: value),
          ),
          size: size,
        );
        expect(tester.takeException(), isNull);
        final indicator = tester.widget<LinearProgressIndicator>(
          find.byKey(const ValueKey('book_auto_advance_countdown')),
        );
        expect(indicator.value, value.clamp(0.0, 1.0));
        expect(indicator.minHeight, QuarkBookCountdownLine.height);
      }
    });

    testWidgets('exposes accessible progress semantics', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await pumpAt(tester, const QuarkBookCountdownLine(progress: 0.72));
        final node = tester.getSemantics(find.byType(QuarkBookCountdownLine));
        expect(node.label, contains('Auto page turn countdown'));
        expect(node.value, '72%');

        await pumpAt(
          tester,
          const QuarkBookCountdownLine(progress: 0.72, isPaused: true),
        );
        final pausedNode = tester.getSemantics(
          find.byType(QuarkBookCountdownLine),
        );
        expect(pausedNode.label, contains('Auto page turn paused'));
      } finally {
        handle.dispose();
      }
    });

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: running and paused fills take token colors', (
        tester,
      ) async {
        await pumpAt(
          tester,
          const QuarkBookCountdownLine(progress: 0.5),
          brightness: brightness,
        );
        final running = tester.widget<LinearProgressIndicator>(
          find.byKey(const ValueKey('book_auto_advance_countdown')),
        );
        expect(running.backgroundColor, tokens.border);
        expect(running.valueColor?.value, tokens.primary);

        await pumpAt(
          tester,
          const QuarkBookCountdownLine(progress: 0.5, isPaused: true),
          brightness: brightness,
        );
        final paused = tester.widget<LinearProgressIndicator>(
          find.byKey(const ValueKey('book_auto_advance_countdown')),
        );
        expect(paused.backgroundColor, tokens.border);
        expect(paused.valueColor?.value, tokens.mutedForeground);
      });
    }
  });

  /// Compact on-screen controls for hands-free auto-advance (#4915): renders
  /// speed, slower/faster, pause/resume, and stop controls at narrow and wide
  /// viewports, honors disabled bounds, uses theme tokens, and clears tap-target
  /// and text-scale checks.
  group('QuarkBookAutoAdvanceBar', () {
    Widget bar({
      int wordsPerMinute = 250,
      bool isPaused = false,
      VoidCallback? onSlower,
      VoidCallback? onFaster,
      VoidCallback? onTogglePause,
      VoidCallback? onStop,
    }) => Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: QuarkBookAutoAdvanceBar(
          wordsPerMinute: wordsPerMinute,
          isPaused: isPaused,
          onSlower: onSlower,
          onFaster: onFaster,
          onTogglePause: onTogglePause ?? () {},
          onStop: onStop ?? () {},
        ),
      ),
    );

    testBothViewports(
      'lays out without overflow in running and paused states',
      (tester, size) async {
        for (final paused in [false, true]) {
          await pumpAt(
            tester,
            bar(isPaused: paused, onSlower: () {}, onFaster: () {}),
            size: size,
          );
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey('book_auto_advance_bar')),
            findsOneWidget,
          );
          expect(find.text('250 wpm'), findsOneWidget);
          expect(
            find.byIcon(paused ? QuarkIcons.play_arrow : QuarkIcons.pause),
            findsOneWidget,
          );
        }
      },
    );

    testWidgets(
      'fires every callback once in order and emits documented keys',
      (tester) async {
        final events = <String>[];
        await pumpAt(
          tester,
          bar(
            onSlower: () => events.add('slower'),
            onFaster: () => events.add('faster'),
            onTogglePause: () => events.add('togglePause'),
            onStop: () => events.add('stop'),
          ),
        );

        expect(
          find.byKey(const ValueKey('book_auto_advance_speed')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('book_auto_advance_slower')),
        );
        await tester.tap(
          find.byKey(const ValueKey('book_auto_advance_faster')),
        );
        await tester.tap(
          find.byKey(const ValueKey('book_auto_advance_pause_resume')),
        );
        await tester.tap(find.byKey(const ValueKey('book_auto_advance_stop')));
        await tester.pump();

        expect(events, ['slower', 'faster', 'togglePause', 'stop']);
      },
    );

    testWidgets('disables slower and faster buttons when callbacks are null', (
      tester,
    ) async {
      await pumpAt(tester, bar(onSlower: null, onFaster: null));
      final slower = tester.widget<IconButton>(
        find.byKey(const ValueKey('book_auto_advance_slower')),
      );
      final faster = tester.widget<IconButton>(
        find.byKey(const ValueKey('book_auto_advance_faster')),
      );
      expect(slower.onPressed, isNull);
      expect(faster.onPressed, isNull);
    });

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: dims the speed readout while paused', (
        tester,
      ) async {
        await pumpAt(
          tester,
          bar(onSlower: () {}, onFaster: () {}),
          brightness: brightness,
        );
        final runningSpeed = tester.widget<Text>(
          find.byKey(const ValueKey('book_auto_advance_speed')),
        );
        expect(runningSpeed.style?.color, tokens.foreground);

        await pumpAt(
          tester,
          bar(isPaused: true, onSlower: () {}, onFaster: () {}),
          brightness: brightness,
        );
        final pausedSpeed = tester.widget<Text>(
          find.byKey(const ValueKey('book_auto_advance_speed')),
        );
        expect(pausedSpeed.style?.color, tokens.mutedForeground);
      });
    }

    testBothViewports('meets tap target guidelines', (tester, size) async {
      await pumpAt(
        tester,
        bar(onSlower: () {}, onFaster: () {}),
        size: size,
      );
      await expectTapTargetGuidelines(tester);
    });

    testTextScales('holds together at large text scales', (tester, size) async {
      await pumpAt(
        tester,
        bar(wordsPerMinute: 800, onSlower: () {}, onFaster: () {}),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });
  });
}

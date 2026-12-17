import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The reading progress footer (#4851): renders each progress choice cleanly
/// at narrow and wide viewports, never overflows on a phone with the longest
/// label, cycles via [QuarkBookFooter.onTap], and takes colors from tokens.
void main() {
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
    testBothViewports('renders ${display.name} cleanly', (tester, size) async {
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

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: uses background and mutedForeground tokens', (
      tester,
    ) async {
      await pumpAt(
        tester,
        footerFor(BookProgressDisplay.page, onTap: () {}),
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
      final material = tester.widget<Material>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('book_footer')),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, tokens.background);
      final text = tester.widget<Text>(
        find.byKey(const ValueKey('book_footer_text')),
      );
      expect(text.style?.color, tokens.mutedForeground);
    });
  }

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
        QuarkBookFooter.formatTimeLeft(const Duration(seconds: 25), 'chapter'),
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
}

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Ten years of photos, newest first as the default date sort lists them:
/// 2020 is the busy year, with five times the photos of any other.
List<PhotoTimelineMonth> tenYears() => [
  for (var year = 2025; year >= 2016; year--)
    for (var month = 12; month >= 1; month--)
      PhotoTimelineMonth(
        year: year,
        month: month,
        count: year == 2020 ? 500 : 100,
      ),
];

void main() {
  Widget scrubber({
    List<PhotoTimelineMonth>? months,
    int value = 0,
    List<int>? changes,
    List<String>? events,
  }) => Stack(
    children: [
      Positioned(
        top: 0,
        right: 0,
        bottom: 0,
        child: PhotoTimelineScrubber(
          months: months ?? tenYears(),
          value: value,
          onChanged: (i) => changes?.add(i),
          onChangeStart: () => events?.add('start'),
          onChangeEnd: () => events?.add('end'),
        ),
      ),
    ],
  );

  final label = find.byKey(const ValueKey('photo_timeline_scrubber_label'));
  final thumb = find.byKey(const ValueKey('photo_timeline_scrubber_thumb'));
  Finder year(int y) => find.byKey(ValueKey('photo_timeline_scrubber_year_$y'));

  testBothViewports('lays out its track and year marks', (tester, size) async {
    await pumpAt(tester, scrubber(), size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('photo_timeline_scrubber')), findsOne);
    expect(thumb, findsOne);
    expect(year(2025), findsOne);
    expect(year(2020), findsOne);
    expect(
      tester.getSize(find.byType(PhotoTimelineScrubber)).width,
      PhotoTimelineScrubber.width,
    );
  });

  testBothViewports('spaces the years by how many photos they hold', (
    tester,
    size,
  ) async {
    await pumpAt(tester, scrubber(), size: size);

    double y(int year) => tester
        .getCenter(find.byKey(ValueKey('photo_timeline_scrubber_year_$year')))
        .dy;
    // 2020 holds five times what 2021 does, so it runs five times as far
    // down the track before 2019 begins.
    final quiet = y(2020) - y(2021);
    final busy = y(2019) - y(2020);
    expect(busy / quiet, closeTo(5, 0.2));
  });

  testBothViewports('shows the month only while the thumb is dragged', (
    tester,
    size,
  ) async {
    final changes = <int>[];
    final events = <String>[];
    await pumpAt(
      tester,
      scrubber(changes: changes, events: events),
      size: size,
    );
    expect(label, findsNothing);

    final gesture = await tester.startGesture(tester.getCenter(thumb));
    final target = tester.getCenter(year(2017)) + const Offset(0, 2);
    await gesture.moveTo(Offset(tester.getCenter(thumb).dx, target.dy));
    await tester.pump();

    expect(events, ['start']);
    expect(label, findsOne);
    expect(
      find.descendant(of: label, matching: find.textContaining('2017')),
      findsOne,
    );
    // The thumb follows the finger, and the label sits beside it.
    expect(tester.getCenter(thumb).dy, closeTo(target.dy, 1));
    expect(tester.getCenter(label).dy, closeTo(target.dy, 1));
    expect(tester.getRect(label).right, lessThan(tester.getRect(thumb).left));
    // The photo reported is in 2017: the timeline index of its first month.
    final months = tenYears();
    final first2017 = months
        .takeWhile((m) => m.year > 2017)
        .fold<int>(0, (sum, m) => sum + m.count);
    expect(changes.last, inInclusiveRange(first2017, first2017 + 100));

    await gesture.up();
    await tester.pump();
    expect(events, ['start', 'end']);
    expect(label, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('never shows the month while the grid scrolls', (
    tester,
    size,
  ) async {
    await pumpAt(tester, scrubber(value: 0), size: size);
    final top = tester.getCenter(thumb).dy;

    // The grid scrolling moves the value the scrubber is handed.
    for (final value in [500, 4000, 9000]) {
      await pumpAt(tester, scrubber(value: value), size: size);
      expect(label, findsNothing);
    }
    expect(tester.getCenter(thumb).dy, greaterThan(top));
  });

  testBothViewports('works the same under reduced motion', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: scrubber(),
      ),
      size: size,
    );
    final gesture = await tester.startGesture(tester.getCenter(thumb));
    await gesture.moveBy(const Offset(0, 120));
    await tester.pump();
    expect(label, findsOne);
    await gesture.up();
    await tester.pump();
    expect(label, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('moves a month at a time from the keyboard', (tester) async {
    final changes = <int>[];
    await pumpAt(tester, scrubber(value: 150, changes: changes));

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);

    // Photo 150 is in the second month, November 2025; the next month
    // starts at 200 and the one before at 0. The last month starts 100
    // before the end.
    final total = tenYears().fold<int>(0, (sum, m) => sum + m.count);
    expect(changes, [200, 0, total - 100, 0]);
  });

  testWidgets('is a slider that announces the month', (tester) async {
    final handle = tester.ensureSemantics();
    final changes = <int>[];
    await pumpAt(tester, scrubber(value: 150, changes: changes));

    final node = find.bySemanticsLabel('Timeline');
    expect(
      tester.getSemantics(node),
      matchesSemantics(
        label: 'Timeline',
        value: 'November 2025',
        increasedValue: 'October 2025',
        decreasedValue: 'December 2025',
        isSlider: true,
        isFocusable: true,
        hasFocusAction: true,
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );

    tester.semantics.increase(find.semantics.byLabel('Timeline'));
    tester.semantics.decrease(find.semantics.byLabel('Timeline'));
    expect(changes, [200, 0]);
    handle.dispose();
  });

  testWidgets('draws nothing for an empty library', (tester) async {
    await pumpAt(tester, scrubber(months: const []));

    expect(thumb, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disambiguates year label keys when a year repeats (#4564)', (
    tester,
  ) async {
    final repeated = const [
      PhotoTimelineMonth(year: 2025, month: 6, count: 100),
      PhotoTimelineMonth(year: 2024, month: 6, count: 100),
      PhotoTimelineMonth(year: 2025, month: 3, count: 100),
    ];
    await pumpAt(tester, scrubber(months: repeated));

    expect(tester.takeException(), isNull);
    expect(year(2025), findsOne);
    expect(year(2024), findsOne);
    expect(
      find.byKey(const ValueKey('photo_timeline_scrubber_year_2025_1')),
      findsOne,
    );
  });
}

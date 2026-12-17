import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The "Page turning" section of the reader's Aa panel (#4915): starts/stops
/// auto-advance in paged or scrolling mode, toggles "Stop at chapter end",
/// and holds together at both viewports and large text scales.
void main() {
  testBothViewports('renders and fires callbacks at both viewports', (
    tester,
    size,
  ) async {
    var toggles = 0;
    final chapterEndChoices = <bool>[];
    await pumpAt(
      tester,
      Padding(
        padding: const EdgeInsets.all(24),
        child: QuarkReaderPageTurningControl(
          active: false,
          stopAtChapterEnd: false,
          wordsPerMinute: 250,
          onToggleAutoAdvance: () => toggles++,
          onStopAtChapterEndChanged: chapterEndChoices.add,
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Page turning'), findsOneWidget);
    expect(find.text('250 wpm'), findsOneWidget);
    expect(find.text('Start auto page turn'), findsOneWidget);
    expect(find.text('Stop at chapter end'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader_auto_advance_toggle')));
    await tester.tap(find.byKey(const ValueKey('reader_stop_at_chapter_end')));
    await tester.pump();

    expect(toggles, 1);
    expect(chapterEndChoices, [true]);
  });

  testWidgets('adapts button copy for active state and scrolling mode', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkReaderPageTurningControl(
        active: true,
        stopAtChapterEnd: true,
        mode: BookReadingMode.paged,
        onToggleAutoAdvance: () {},
        onStopAtChapterEndChanged: (_) {},
      ),
    );
    expect(find.text('Stop auto page turn'), findsOneWidget);

    await pumpAt(
      tester,
      QuarkReaderPageTurningControl(
        active: false,
        stopAtChapterEnd: false,
        mode: BookReadingMode.scrolling,
        onToggleAutoAdvance: () {},
        onStopAtChapterEndChanged: (_) {},
      ),
    );
    expect(find.text('Start auto-scroll'), findsOneWidget);

    await pumpAt(
      tester,
      QuarkReaderPageTurningControl(
        active: true,
        stopAtChapterEnd: false,
        mode: BookReadingMode.scrolling,
        onToggleAutoAdvance: () {},
        onStopAtChapterEndChanged: (_) {},
      ),
    );
    expect(find.text('Stop auto-scroll'), findsOneWidget);
  });

  testBothViewports('meets tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      Padding(
        padding: const EdgeInsets.all(24),
        child: QuarkReaderPageTurningControl(
          active: false,
          stopAtChapterEnd: false,
          wordsPerMinute: 250,
          onToggleAutoAdvance: () {},
          onStopAtChapterEndChanged: (_) {},
        ),
      ),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together at large text scales', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: QuarkReaderPageTurningControl(
            active: false,
            stopAtChapterEnd: true,
            wordsPerMinute: 250,
            onToggleAutoAdvance: () {},
            onStopAtChapterEndChanged: (_) {},
          ),
        ),
      ),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}

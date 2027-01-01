import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The audiobook row (#4931): skip back and forward, the sleep timer and its
/// menu, and the bookmark buttons, each reporting out.
void main() {
  Future<List<Object>> pumpControls(
    WidgetTester tester, {
    Size size = wideViewport,
    Duration? sleepRemaining,
    bool chapters = true,
  }) async {
    final calls = <Object>[];
    await pumpAt(
      tester,
      Center(
        child: MusicAudiobookControls(
          onSkipBack: () => calls.add('back'),
          onSkipForward: () => calls.add('forward'),
          sleepRemaining: sleepRemaining,
          onSleepAfter: calls.add,
          onSleepAtChapterEnd: chapters ? () => calls.add('chapter') : null,
          onSleepOff: () => calls.add('off'),
          onAddBookmark: () => calls.add('add'),
          onOpenBookmarks: () => calls.add('list'),
        ),
      ),
      size: size,
    );
    return calls;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  testBothViewports('fits the viewport with the timer running', (
    tester,
    size,
  ) async {
    await pumpControls(
      tester,
      size: size,
      sleepRemaining: const Duration(hours: 1, minutes: 2, seconds: 3),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('1:02:03'), findsOneWidget);
    expect(find.text('15'), findsOneWidget);
    expect(find.text('30'), findsOneWidget);
    final row = tester.getRect(find.byType(MusicAudiobookControls));
    expect(row.width, lessThanOrEqualTo(size.width));
  });

  testWidgets('the skip and bookmark buttons report out', (tester) async {
    final calls = await pumpControls(tester);

    await tapKey(tester, 'music_audiobook_skip_back');
    await tapKey(tester, 'music_audiobook_skip_forward');
    await tapKey(tester, 'music_audiobook_add_bookmark');
    await tapKey(tester, 'music_audiobook_bookmarks');

    expect(calls, ['back', 'forward', 'add', 'list']);
    expect(find.byTooltip('Back 15 seconds (←)'), findsOneWidget);
    expect(find.byTooltip('Forward 30 seconds (→)'), findsOneWidget);
  });

  testWidgets('the sleep menu offers each length and the chapter end', (
    tester,
  ) async {
    final calls = await pumpControls(tester);

    await tapKey(tester, 'music_audiobook_sleep');
    for (final minutes in [15, 30, 45, 60]) {
      expect(find.byKey(ValueKey('music_sleep_$minutes')), findsOneWidget);
    }
    expect(find.text('1 hour'), findsOneWidget);
    expect(find.byKey(const ValueKey('music_sleep_off')), findsNothing);
    await tapKey(tester, 'music_sleep_30');

    await tapKey(tester, 'music_audiobook_sleep');
    await tapKey(tester, 'music_sleep_chapter_end');

    expect(calls, [const Duration(minutes: 30), 'chapter']);
  });

  testWidgets('a running timer can be turned off', (tester) async {
    final calls = await pumpControls(
      tester,
      sleepRemaining: const Duration(minutes: 5),
    );

    expect(find.text('5:00'), findsOneWidget);
    await tapKey(tester, 'music_audiobook_sleep');
    await tapKey(tester, 'music_sleep_off');

    expect(calls, ['off']);
  });

  testWidgets('without chapters the menu leaves the chapter end out', (
    tester,
  ) async {
    await pumpControls(tester, chapters: false);

    await tapKey(tester, 'music_audiobook_sleep');

    expect(find.byKey(const ValueKey('music_sleep_chapter_end')), findsNothing);
  });

  testWidgets('meets the tap-target guidelines', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpControls(tester, sleepRemaining: const Duration(minutes: 5));

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });
}

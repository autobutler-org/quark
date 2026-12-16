import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The chapter row: it names the chapter playing, and its buttons seek to
/// the chapter before and after.
void main() {
  const chapters = [
    ChapterItem(start: Duration.zero, title: 'Opening'),
    ChapterItem(start: Duration(minutes: 10), title: 'The Middle'),
    ChapterItem(start: Duration(minutes: 20)),
  ];

  Future<List<Object>> pumpBar(
    WidgetTester tester,
    Duration position, {
    Size size = wideViewport,
    List<ChapterItem> chapters = chapters,
  }) async {
    final calls = <Object>[];
    await pumpAt(
      tester,
      Center(
        child: MusicChapterBar(
          chapters: chapters,
          position: position,
          onSeek: calls.add,
          onOpenList: () => calls.add('list'),
        ),
      ),
      size: size,
    );
    return calls;
  }

  Future<void> tapKey(WidgetTester tester, String key) =>
      tester.tap(find.byKey(ValueKey(key)));

  testBothViewports('names the chapter playing and fits the viewport', (
    tester,
    size,
  ) async {
    await pumpBar(
      tester,
      const Duration(minutes: 12),
      size: size,
      chapters: [
        chapters[0],
        ChapterItem(start: const Duration(minutes: 10), title: 'Long ' * 40),
      ],
    );

    expect(find.text('Chapter 2 of 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final bar = tester.getRect(find.byType(MusicChapterBar));
    expect(bar.width, lessThanOrEqualTo(size.width));
  });

  testWidgets('an unnamed chapter shows its number', (tester) async {
    await pumpBar(tester, const Duration(minutes: 25));

    expect(find.text('Chapter 3 of 3'), findsOneWidget);
    expect(find.text('Chapter 3'), findsOneWidget);
  });

  testWidgets('previous goes to the chapter start, then the one before', (
    tester,
  ) async {
    var calls = await pumpBar(tester, const Duration(minutes: 12));
    await tapKey(tester, 'music_chapter_bar_previous');
    expect(calls, [const Duration(minutes: 10)]);

    calls = await pumpBar(tester, const Duration(minutes: 10, seconds: 2));
    await tapKey(tester, 'music_chapter_bar_previous');
    expect(calls, [Duration.zero]);
  });

  testWidgets('next goes to the next chapter and stops at the last', (
    tester,
  ) async {
    var calls = await pumpBar(tester, const Duration(minutes: 12));
    await tapKey(tester, 'music_chapter_bar_next');
    expect(calls, [const Duration(minutes: 20)]);

    await pumpBar(tester, const Duration(minutes: 25));
    final next = tester.widget<IconButton>(
      find.byKey(const ValueKey('music_chapter_bar_next')),
    );
    expect(next.onPressed, isNull);
  });

  testWidgets('before the first chapter, next goes to it', (tester) async {
    final calls = await pumpBar(
      tester,
      Duration.zero,
      chapters: const [ChapterItem(start: Duration(seconds: 30), title: 'A')],
    );

    expect(find.text('Chapter 1 of 1'), findsOneWidget);
    await tapKey(tester, 'music_chapter_bar_next');
    expect(calls, [const Duration(seconds: 30)]);
  });

  testWidgets('tapping the name opens the list', (tester) async {
    final calls = await pumpBar(tester, const Duration(minutes: 1));
    await tapKey(tester, 'music_chapter_bar_title');
    expect(calls, ['list']);
  });

  testWidgets('draws nothing without chapters', (tester) async {
    await pumpBar(tester, Duration.zero, chapters: const []);

    expect(find.byKey(const ValueKey('music_chapter_bar_next')), findsNothing);
  });

  testWidgets('meets the tap-target guidelines', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpBar(tester, const Duration(minutes: 12));

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The scrubber across a book (#4846): its label, a drag that only moves on
/// release, a tap on the track, and the chapter buttons that make dragging
/// optional.
void main() {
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
      chapterNames: const ['Chapter 1', 'Chapter 2', 'Chapter 3', 'Chapter 4'],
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
    expect(tester.getCenter(label).dx, closeTo(rect.center.dx, rect.width / 4));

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

  testWidgets('the buttons go to the chapter before and after', (tester) async {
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
}

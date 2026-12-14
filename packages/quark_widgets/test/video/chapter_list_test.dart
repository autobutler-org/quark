import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A video's chapters to jump between: each one's time and name, the one
/// playing highlighted, a tap reported by index, and its loading, error and
/// empty states.
void main() {
  const chapters = [
    ChapterItem(start: Duration.zero, title: 'Opening'),
    ChapterItem(start: Duration(minutes: 5, seconds: 30)),
    ChapterItem(
      start: Duration(hours: 1, minutes: 2, seconds: 3),
      title: 'A chapter whose name runs on long enough to need two lines',
    ),
  ];

  ListTile tile(WidgetTester tester, int index) => tester.widget<ListTile>(
    find.descendant(
      of: find.byKey(ValueKey('chapter_list_tile_$index')),
      matching: find.byType(ListTile),
    ),
  );

  test('indexAt is the last chapter that has started', () {
    expect(ChapterItem.indexAt(chapters, Duration.zero), 0);
    expect(ChapterItem.indexAt(chapters, const Duration(minutes: 6)), 1);
    expect(ChapterItem.indexAt(chapters, const Duration(hours: 2)), 2);
    expect(
      ChapterItem.indexAt([
        const ChapterItem(start: Duration(seconds: 5)),
      ], Duration.zero),
      -1,
    );
  });

  testBothViewports('lists each chapter with its time and name', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      ChapterList(
        chapters: chapters,
        position: const Duration(minutes: 6),
        onSelected: (_) {},
      ),
      size: size,
    );
    expect(find.text('0:00'), findsOneWidget);
    expect(find.text('Opening'), findsOneWidget);
    expect(find.text('5:30'), findsOneWidget);
    // A chapter with no name is numbered.
    expect(find.text('Chapter 2'), findsOneWidget);
    expect(find.text('1:02:03'), findsOneWidget);
    expect(tile(tester, 0).selected, isFalse);
    expect(tile(tester, 1).selected, isTrue);
    expect(tile(tester, 2).selected, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap reports the chapter index', (tester) async {
    final picked = <int>[];
    await pumpAt(
      tester,
      ChapterList(
        chapters: chapters,
        position: Duration.zero,
        onSelected: picked.add,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('chapter_list_tile_2')));
    expect(picked, [2]);
  });

  testBothViewports('shows loading, error and empty states', (
    tester,
    size,
  ) async {
    Future<void> pump({bool isLoading = false, String? error}) => pumpAt(
      tester,
      ChapterList(
        chapters: const [],
        position: Duration.zero,
        isLoading: isLoading,
        error: error,
        onSelected: (_) {},
      ),
      size: size,
    );
    await pump(isLoading: true);
    expect(find.byKey(const ValueKey('chapter_list_loading')), findsOneWidget);
    await pump(error: "Couldn't load the chapters.");
    expect(find.byKey(const ValueKey('chapter_list_error')), findsOneWidget);
    expect(find.text("Couldn't load the chapters."), findsOneWidget);
    await pump();
    expect(find.byKey(const ValueKey('chapter_list_empty')), findsOneWidget);
  });
}

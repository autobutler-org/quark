import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_selectable_slice.dart';

import '../support/pump.dart';

/// Verifies `QuarkBookView.highlightedRange` paints a search-match highlight on
/// the matched text in both paged and scrolling reading modes (#4876).
void main() {
  final blocks = [
    QuarkDocumentHeading(
      level: 1,
      runs: [const QuarkDocumentRun(text: 'Chapter One')],
      characters: 11,
    ),
    QuarkDocumentParagraph(
      runs: [
        const QuarkDocumentRun(
          text: 'He spoke of buried treasure hidden on the island.',
        ),
      ],
      characters: 49,
    ),
  ];

  final matchRange = BookLocatorRange(
    start: const BookLocator(chapter: 0, block: 1, offset: 19),
    end: const BookLocator(chapter: 0, block: 1, offset: 27),
  );

  for (final mode in BookReadingMode.values) {
    testWidgets('highlights active search match in ${mode.name} mode', (
      tester,
    ) async {
      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(blocks),
          mode: mode,
          highlightedRange: matchRange,
        ),
      );
      await tester.pumpAndSettle();

      final painters = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((w) => w.painter)
          .whereType<BookSliceHighlightPainter>()
          .toList();
      expect(painters, isNotEmpty);

      final matchingRects = [
        for (final painter in painters)
          if (painter.highlightedRange != null)
            ...painter.rectsForRange(painter.highlightedRange!),
      ];
      expect(matchingRects, isNotEmpty);
      expect(tester.takeException(), isNull);

      // Clearing highlightedRange removes the highlight.
      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(blocks),
          mode: mode,
          highlightedRange: null,
        ),
      );
      await tester.pumpAndSettle();

      final clearedPainters = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((w) => w.painter)
          .whereType<BookSliceHighlightPainter>()
          .toList();
      expect(clearedPainters.every((p) => p.highlightedRange == null), isTrue);
    });
  }
}

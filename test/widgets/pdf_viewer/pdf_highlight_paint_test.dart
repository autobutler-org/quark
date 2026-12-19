import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark/utils/pdf_reader_utils.dart';
import 'package:quark/widgets/pdf_viewer/pdf_view_layout.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A letter-sized page, all the layouts read of one.
class _Page implements PdfPage {
  _Page(this.pageNumber);

  @override
  final int pageNumber;

  @override
  double get width => 612;

  @override
  double get height => 792;

  @override
  PdfPageRotation get rotation => PdfPageRotation.none;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Paints page [pageNumber]'s [highlights] over [pageRect], as pdfrx's
/// `pagePaintCallbacks` would.
class _HighlightPainter extends CustomPainter {
  _HighlightPainter(this.pageRect, this.highlights, this.palette);

  final Rect pageRect;
  final List<PdfHighlight> highlights;
  final QuarkReaderPalette palette;

  @override
  void paint(ui.Canvas canvas, Size size) => paintPdfHighlights(
    canvas,
    pageRect,
    1,
    highlights: highlights,
    palette: palette,
  );

  @override
  bool shouldRepaint(_HighlightPainter old) => true;
}

/// The first page's rectangle in [layout] for a three-page PDF in [viewport].
Rect firstPage(PdfPageLayoutStrategy layout, Size viewport) => layout
    .resolve(
      PdfPageLayoutContext(
        pages: [for (var n = 1; n <= 3; n++) _Page(n)],
        viewport: viewport,
        paged: false,
      ),
    )
    .pageLayouts
    .first;

void main() {
  const viewport = Size(400, 700);
  const line = Rect.fromLTRB(0.1, 0.1, 0.9, 0.125);
  const highlight = PdfHighlight(
    id: 'h1',
    page: 1,
    rects: [line],
    color: BookHighlightColor.green,
  );
  final white = QuarkReaderPalettes.standard.white;

  Future<void> pumpPaint(
    WidgetTester tester,
    Rect pageRect,
    QuarkReaderPalette palette,
  ) => tester.pumpWidget(
    CustomPaint(
      size: viewport,
      painter: _HighlightPainter(pageRect, const [highlight], palette),
    ),
  );

  Rect onPage(Rect pageRect, Rect fraction) => Rect.fromLTRB(
    pageRect.left + fraction.left * pageRect.width,
    pageRect.top + fraction.top * pageRect.height,
    pageRect.left + fraction.right * pageRect.width,
    pageRect.top + fraction.bottom * pageRect.height,
  );

  testWidgets('draws over the same words at two zoom levels', (tester) async {
    final page = firstPage(pdfLayoutFor(const PdfViewSettings()), viewport);
    for (final zoom in [1.0, 2.5]) {
      final pageRect = Rect.fromLTWH(
        page.left * zoom,
        page.top * zoom,
        page.width * zoom,
        page.height * zoom,
      );
      await pumpPaint(tester, pageRect, white);
      expect(
        find.byType(CustomPaint),
        paints..rect(
          rect: onPage(pageRect, line),
          color: white.highlightFor(BookHighlightColor.green),
        ),
        reason: 'zoom $zoom',
      );
    }
  });

  testWidgets('follows the page when margins are trimmed', (tester) async {
    const ink = PdfPageBounds(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9);
    final trimmed = firstPage(
      PdfTrimmedSequentialLayout(
        trim: PdfMarginTrim(odd: ink, even: ink),
        fitMode: PdfFitMode.fill,
      ),
      viewport,
    );
    final untrimmed = firstPage(
      pdfLayoutFor(const PdfViewSettings()),
      viewport,
    );
    // Trimming grows and shifts the page so its ink fills the width.
    expect(trimmed.width, greaterThan(untrimmed.width));
    await pumpPaint(tester, trimmed, white);
    final drawn = onPage(trimmed, line);
    final inkRect = pdfTrimmedInkRect(trimmed, ink);
    expect(drawn.left, closeTo(inkRect.left, 0.001));
    expect(drawn.right, closeTo(inkRect.right, 0.001));
    expect(drawn.top, closeTo(inkRect.top, 0.001));
    expect(find.byType(CustomPaint), paints..rect(rect: drawn));
  });

  testWidgets('a dark or sepia page draws its palette color', (tester) async {
    final palettes = QuarkReaderPalettes.standard;
    expect(
      pdfHighlightPalette(palettes, PdfPageColor.original),
      palettes.white,
    );
    expect(pdfHighlightPalette(palettes, PdfPageColor.sepia), palettes.sepia);
    expect(pdfHighlightPalette(palettes, PdfPageColor.dark), palettes.dark);
    final page = firstPage(pdfLayoutFor(const PdfViewSettings()), viewport);
    await pumpPaint(tester, page, palettes.dark);
    expect(
      find.byType(CustomPaint),
      paints..rect(color: palettes.dark.highlightFor(BookHighlightColor.green)),
    );
  });

  testWidgets('another page draws nothing', (tester) async {
    final page = firstPage(pdfLayoutFor(const PdfViewSettings()), viewport);
    await tester.pumpWidget(
      CustomPaint(
        size: viewport,
        painter: _HighlightPainter(page, const [
          PdfHighlight(id: 'h2', page: 2, rects: [line]),
        ], white),
      ),
    );
    expect(find.byType(CustomPaint), isNot(paints..rect()));
  });

  test('a tap finds the highlight under it on its page', () {
    const pages = [
      Rect.fromLTWH(0, 0, 400, 500),
      Rect.fromLTWH(0, 510, 400, 500),
    ];
    const second = PdfHighlight(id: 'h2', page: 2, rects: [line]);
    final highlights = const [highlight, second];
    expect(pdfHighlightAt(highlights, pages, const Offset(200, 56)), highlight);
    expect(pdfHighlightAt(highlights, pages, const Offset(200, 566)), second);
    expect(pdfHighlightAt(highlights, pages, const Offset(200, 300)), isNull);
    expect(
      pdfHighlightBounds(second, pages[1]),
      const Rect.fromLTRB(40, 560, 360, 572.5),
    );
  });
}

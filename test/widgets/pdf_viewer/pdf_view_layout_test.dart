import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/models/pdf_margin_bounds.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/widgets/pdf_viewer/pdf_view_layout.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A page with configurable size, all the layouts read of one.
class _Page implements PdfPage {
  _Page(this.pageNumber, {this.width = 612, this.height = 792});

  @override
  final int pageNumber;

  @override
  final double width;

  @override
  final double height;

  @override
  PdfPageRotation get rotation => PdfPageRotation.none;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Which pages show together in [layout] for a five-page PDF in [viewport].
List<String> spreads(PdfPageLayoutStrategy layout, Size viewport) => layout
    .resolve(
      PdfPageLayoutContext(
        pages: [for (var n = 1; n <= 5; n++) _Page(n)],
        viewport: viewport,
        paged: true,
      ),
    )
    .spreads
    .map((spread) => spread.label)
    .toList();

void main() {
  const wide = Size(1280, 800);
  const tall = Size(360, 640);

  group('pdfLayoutFor', () {
    test('one page, whole, is a sideways row fitted to the screen', () {
      expect(
        pdfLayoutFor(
          const PdfViewSettings(
            mode: PdfViewMode.onePage,
            fit: PdfPageFit.wholePage,
          ),
        ),
        const SequentialPagesLayout(
          scrollDirection: Axis.horizontal,
          fitMode: PdfFitMode.fit,
        ),
      );
    });

    test('one page at page width is a column filling the width', () {
      expect(
        pdfLayoutFor(const PdfViewSettings(mode: PdfViewMode.onePage)),
        const SequentialPagesLayout(fitMode: PdfFitMode.fill),
      );
    });

    test('scrolling is a column, as the reader always was', () {
      expect(
        pdfLayoutFor(const PdfViewSettings()),
        const SequentialPagesLayout(fitMode: PdfFitMode.fill),
      );
      expect(
        pdfLayoutFor(const PdfViewSettings(fit: PdfPageFit.wholePage)),
        const SequentialPagesLayout(fitMode: PdfFitMode.fit),
      );
    });

    test('two pages carries the cover choice', () {
      final layout = pdfLayoutFor(
        const PdfViewSettings(mode: PdfViewMode.twoPages, coverAlone: false),
      );
      expect(layout, isA<PdfTwoPagesLayout>());
      expect((layout as PdfTwoPagesLayout).coverAlone, isFalse);
    });
  });

  group('PdfTwoPagesLayout', () {
    PdfPageLayoutStrategy twoPages({required bool coverAlone}) => pdfLayoutFor(
      PdfViewSettings(
        mode: PdfViewMode.twoPages,
        fit: PdfPageFit.wholePage,
        coverAlone: coverAlone,
      ),
    );

    test('with the cover alone, the pages after it face in pairs', () {
      expect(spreads(twoPages(coverAlone: true), wide), ['1', '2-3', '4-5']);
    });

    test('without it, the first two pages face', () {
      expect(spreads(twoPages(coverAlone: false), wide), ['1-2', '3-4', '5']);
    });

    test('on a screen taller than wide it shows one page at a time', () {
      expect(spreads(twoPages(coverAlone: true), tall), [
        '1',
        '2',
        '3',
        '4',
        '5',
      ]);
    });
  });

  group('pdfPagingFor', () {
    test('scrolling turns no pages', () {
      expect(
        pdfPagingFor(const PdfViewSettings(), reduceMotion: false),
        isNull,
      );
    });

    test('one and two pages turn, sliding, or jumping under reduced '
        'motion', () {
      for (final mode in [PdfViewMode.onePage, PdfViewMode.twoPages]) {
        final view = PdfViewSettings(mode: mode);
        expect(pdfPagingFor(view, reduceMotion: false), const PdfPaging());
        expect(pdfPagingFor(view, reduceMotion: true)?.duration, Duration.zero);
      }
    });
  });

  group('pdfTapTurn', () {
    int turn(double x, {bool zoomedIn = false, bool paged = true}) =>
        pdfTapTurn(x: x, width: 300, zoomedIn: zoomedIn, paged: paged);

    test('the left third goes back, the right on, the middle neither', () {
      expect(turn(20), -1);
      expect(turn(150), 0);
      expect(turn(280), 1);
    });

    test('a tap turns nothing while the page is zoomed in', () {
      expect(turn(20, zoomedIn: true), 0);
      expect(turn(280, zoomedIn: true), 0);
    });

    test('a tap turns nothing while the pages scroll', () {
      expect(turn(280, paged: false), 0);
    });
  });

  group('PdfTrimmedLayout', () {
    // Odd pages have wider left gutter (0.20..0.90), even wider right
    // (0.10..0.80); both have ink width 0.70 of the page.
    const asymmetric = PdfMarginBounds(
      odd: Rect.fromLTRB(0.20, 0.12, 0.90, 0.88),
      even: Rect.fromLTRB(0.10, 0.12, 0.80, 0.88),
      medianAspect: 612 / 792,
      outliers: {1},
    );

    test('falls back to untrimmed when trim is off or margins are missing', () {
      expect(
        pdfLayoutFor(
          const PdfViewSettings(trimMargins: false),
          margins: asymmetric,
        ),
        isNot(isA<PdfTrimmedLayout>()),
      );
      expect(
        pdfLayoutFor(const PdfViewSettings(trimMargins: true)),
        isNot(isA<PdfTrimmedLayout>()),
      );
      expect(
        pdfLayoutFor(
          const PdfViewSettings(trimMargins: true),
          margins: const PdfMarginBounds(),
        ),
        isNot(isA<PdfTrimmedLayout>()),
      );
    });

    test('zooms normal pages so their ink fills the viewport width, aligns odd '
        'and even separately, and keeps outlier pages whole', () {
      final layout = pdfLayoutFor(
        const PdfViewSettings(trimMargins: true),
        margins: asymmetric,
      );
      expect(layout, isA<PdfTrimmedLayout>());

      final pages = [
        _Page(1), // outlier (cover/title) -> whole
        _Page(2), // even -> crop 0.10..0.80
        _Page(3), // odd -> crop 0.20..0.90
        _Page(4, width: 792, height: 612), // landscape foldout -> whole
      ];
      final resolved = layout.resolve(
        PdfPageLayoutContext(pages: pages, viewport: tall),
      );
      expect(resolved.documentSize.width, tall.width);
      expect(resolved.fitMode, PdfFitMode.fill);

      final avail = tall.width - resolved.margin * 2;
      // Page 1 (outlier): fits whole within [margin, viewport.width - margin].
      final p1 = resolved.pageLayouts[0];
      expect(p1.left, closeTo(resolved.margin, 0.5));
      expect(p1.width, closeTo(avail, 0.5));

      // Page 2 (even): zoomed wider than viewport so ink [0.10..0.80] fills
      // [margin, viewport.width - margin].
      final p2 = resolved.pageLayouts[1];
      expect(p2.width, greaterThan(avail * 1.3));
      expect(p2.left + p2.width * 0.10, closeTo(resolved.margin, 0.5));
      expect(
        p2.left + p2.width * 0.80,
        closeTo(tall.width - resolved.margin, 0.5),
      );

      // Page 3 (odd): shifted further left so ink [0.20..0.90] fills the same
      // visible region.
      final p3 = resolved.pageLayouts[2];
      expect(p3.left, lessThan(p2.left));
      expect(p3.left + p3.width * 0.20, closeTo(resolved.margin, 0.5));
      expect(
        p3.left + p3.width * 0.90,
        closeTo(tall.width - resolved.margin, 0.5),
      );

      // Page 4 (landscape foldout): shown whole.
      final p4 = resolved.pageLayouts[3];
      expect(p4.left, closeTo(resolved.margin, 0.5));
      expect(p4.width, closeTo(avail, 0.5));

      // Consecutive pages never overlap vertically.
      for (var i = 0; i < pages.length - 1; i++) {
        expect(
          resolved.pageLayouts[i].bottom,
          lessThan(resolved.pageLayouts[i + 1].top),
        );
      }
    });

    test('trimmed one-page whole fits horizontally on wide screens without '
        'overlapping pages', () {
      final layout = pdfLayoutFor(
        const PdfViewSettings(
          mode: PdfViewMode.onePage,
          fit: PdfPageFit.wholePage,
          trimMargins: true,
        ),
        margins: asymmetric,
      );
      final resolved = layout.resolve(
        PdfPageLayoutContext(
          pages: [for (var n = 1; n <= 4; n++) _Page(n)],
          viewport: wide,
          paged: true,
        ),
      );
      expect(resolved.primaryAxis, Axis.horizontal);
      expect(resolved.documentSize.height, wide.height);
      // Normal pages are zoomed taller than viewport so top/bottom margins crop.
      expect(resolved.pageLayouts[1].height, greaterThan(wide.height));
      // Pages never overlap along the horizontal scroll axis.
      for (var i = 0; i < 3; i++) {
        expect(
          resolved.pageLayouts[i].right,
          lessThan(resolved.pageLayouts[i + 1].left),
        );
      }
    });

    test('trimmed two-page mode keeps facing spreads non-overlapping', () {
      final layout = pdfLayoutFor(
        const PdfViewSettings(
          mode: PdfViewMode.twoPages,
          fit: PdfPageFit.wholePage,
          coverAlone: true,
          trimMargins: true,
        ),
        margins: asymmetric,
      );
      final resolved = layout.resolve(
        PdfPageLayoutContext(
          pages: [for (var n = 1; n <= 5; n++) _Page(n)],
          viewport: wide,
          paged: true,
        ),
      );
      expect(resolved.spreads.map((s) => s.label).toList(), [
        '1',
        '2-3',
        '4-5',
      ]);
      // Facing pages 2 and 3 sit side by side without overlapping.
      expect(
        resolved.pageLayouts[1].right,
        lessThan(resolved.pageLayouts[2].left),
      );
      // And outer margins of spread 2-3 extend past viewport bounds.
      expect(resolved.pageLayouts[1].left, lessThan(0));
      expect(resolved.pageLayouts[2].right, greaterThan(wide.width));
    });
  });
}

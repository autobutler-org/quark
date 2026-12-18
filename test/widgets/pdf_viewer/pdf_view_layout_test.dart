import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/models/pdf_view_settings.dart';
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
}

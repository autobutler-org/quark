import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The pdfrx layout for [view] (#4903): pdfrx's own layouts, one per mode,
/// so there is no second PDF renderer.
///
/// - One page lays the pages in a row, one to a screen, when the whole
///   page shows, so a sideways swipe turns it as in a book. Fitted to the
///   page's width it lays them in a column instead, so a tall page scrolls
///   down to its foot before the next one.
/// - Two pages is a [PdfTwoPagesLayout].
/// - Scrolling is one long column.
PdfPageLayoutStrategy pdfLayoutFor(PdfViewSettings view) {
  final fitMode = switch (view.fit) {
    PdfPageFit.wholePage => PdfFitMode.fit,
    PdfPageFit.pageWidth => PdfFitMode.fill,
  };
  final onePage = SequentialPagesLayout(
    scrollDirection: view.fit == PdfPageFit.wholePage
        ? Axis.horizontal
        : Axis.vertical,
    fitMode: fitMode,
  );
  return switch (view.mode) {
    PdfViewMode.onePage => onePage,
    PdfViewMode.twoPages => PdfTwoPagesLayout(
      coverAlone: view.coverAlone,
      fitMode: fitMode,
      narrow: onePage,
    ),
    PdfViewMode.scrolling => SequentialPagesLayout(fitMode: fitMode),
  };
}

/// pdfrx's page turning for [view]: none while scrolling, and otherwise one
/// page or spread at a time, sliding into place, or jumping there when
/// [reduceMotion] is set.
PdfPaging? pdfPagingFor(PdfViewSettings view, {required bool reduceMotion}) =>
    view.mode == PdfViewMode.scrolling
    ? null
    : reduceMotion
    ? const PdfPaging(duration: Duration.zero)
    : const PdfPaging();

/// Which way a tap at [x] across a page [width] wide turns it: -1 back for
/// the left third, 1 forward for the right third, and 0 for the middle,
/// which shows and hides the bars, as in the book reader (#4844).
///
/// A tap turns nothing while [zoomedIn], so moving about a zoomed page never
/// turns it by accident, nor while [paged] is false, when the pages scroll.
int pdfTapTurn({
  required double x,
  required double width,
  required bool zoomedIn,
  required bool paged,
}) {
  if (!paged || zoomedIn || width <= 0) return 0;
  if (x < width / 3) return -1;
  if (x > width * 2 / 3) return 1;
  return 0;
}

/// Two pages side by side, as a printed book opens, on a screen wider than
/// it is tall: pdfrx's [FacingPagesLayout], with the first page on its own
/// when [coverAlone] is set so the pages after it face as printed. On a
/// screen taller than it is wide two pages would each be too small to read,
/// so it lays them out as [narrow] instead, and turning the screen switches
/// between the two with the reader's page kept.
@immutable
class PdfTwoPagesLayout extends PdfPageLayoutStrategy {
  /// Creates the layout.
  const PdfTwoPagesLayout({
    required this.coverAlone,
    required this.fitMode,
    required this.narrow,
  });

  /// Whether the first page stands alone.
  final bool coverAlone;

  /// How each spread is sized to the screen.
  final PdfFitMode fitMode;

  /// The layout on a screen taller than it is wide.
  final PdfPageLayoutStrategy narrow;

  @override
  PdfPageLayout resolve(PdfPageLayoutContext context) {
    final viewport = context.viewport;
    return viewport.width > viewport.height
        ? FacingPagesLayout(
            coverPage: coverAlone,
            fitMode: fitMode,
          ).resolve(context)
        : narrow.resolve(context);
  }

  @override
  bool operator ==(Object other) =>
      other is PdfTwoPagesLayout &&
      other.coverAlone == coverAlone &&
      other.fitMode == fitMode &&
      other.narrow == narrow;

  @override
  int get hashCode => Object.hash(coverAlone, fitMode, narrow);
}

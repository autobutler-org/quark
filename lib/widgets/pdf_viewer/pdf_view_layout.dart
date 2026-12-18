import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/models/pdf_margin_bounds.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The pdfrx layout for [view] (#4903, #4904): pdfrx's own layouts, one per
/// mode, so there is no second PDF renderer, or [PdfTrimmedLayout] when
/// [PdfViewSettings.trimMargins] is on and [margins] have margins worth
/// trimming.
///
/// - One page lays the pages in a row, one to a screen, when the whole
///   page shows, so a sideways swipe turns it as in a book. Fitted to the
///   page's width it lays them in a column instead, so a tall page scrolls
///   down to its foot before the next one.
/// - Two pages is a [PdfTwoPagesLayout].
/// - Scrolling is one long column.
PdfPageLayoutStrategy pdfLayoutFor(
  PdfViewSettings view, {
  PdfMarginBounds? margins,
}) {
  if (view.trimMargins && margins != null && margins.hasTrim) {
    return PdfTrimmedLayout(
      mode: view.mode,
      fit: view.fit,
      coverAlone: view.coverAlone,
      margins: margins,
    );
  }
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

/// Lays PDF pages out zoomed past their measured white borders (#4904) so
/// each page's text block fills the screen while keeping outlier pages (full-
/// page figures, title pages, landscape foldouts) whole.
///
/// Each page's ink box from [margins] is scaled to the viewport, and its
/// empty cross-axis borders extend outside `documentSize`, where pdfrx clips
/// them cleanly while keeping `minScale == 1.0`, full-resolution partial
/// rendering, and non-overlapping page slots.
@immutable
class PdfTrimmedLayout extends PdfPageLayoutStrategy {
  /// Creates a trimmed layout for [mode], [fit], [coverAlone] and [margins].
  const PdfTrimmedLayout({
    required this.mode,
    required this.fit,
    required this.coverAlone,
    required this.margins,
    this.margin = 8.0,
    this.spacing = 8.0,
  });

  /// How the pages are arranged.
  final PdfViewMode mode;

  /// Whether the ink block fills the screen width or fits whole.
  final PdfPageFit fit;

  /// Whether the first page stands alone in [PdfViewMode.twoPages].
  final bool coverAlone;

  /// The measured ink bounds and outlier pages for this PDF.
  final PdfMarginBounds margins;

  /// Gap around the trimmed ink block inside the viewport.
  final double margin;

  /// Gap between consecutive pages when scrolling.
  final double spacing;

  @override
  PdfPageLayout resolve(PdfPageLayoutContext context) {
    final pages = context.pages;
    final viewport = context.viewport;
    if (pages.isEmpty) {
      return PdfPageLayout(
        pageLayouts: const [],
        documentSize: Size.zero,
        margin: margin,
      );
    }
    final availW = viewport.width - margin * 2;
    final availH = viewport.height - margin * 2;
    if (availW <= 0 || availH <= 0) {
      return SequentialPagesLayout(
        margin: margin,
        spacing: spacing,
      ).resolve(context);
    }

    if (mode == PdfViewMode.twoPages && viewport.width > viewport.height) {
      return _resolveTwoPages(context, availW, availH);
    }
    if (mode == PdfViewMode.onePage &&
        fit == PdfPageFit.wholePage &&
        viewport.width > viewport.height) {
      return _resolveHorizontal(context, availW, availH);
    }
    return _resolveVertical(context, availW, availH);
  }

  PdfPageLayout _resolveVertical(
    PdfPageLayoutContext context,
    double availW,
    double availH,
  ) {
    final pages = context.pages;
    final viewport = context.viewport;
    final paged = context.paged;
    final rects = <Rect>[];
    var y = paged ? 0.0 : margin;

    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      final crop = margins.cropForPage(
        page.pageNumber,
        width: page.width,
        height: page.height,
      );
      final inkW = math.max(1.0, page.width * crop.width);
      final inkH = math.max(1.0, page.height * crop.height);
      final fillScale = availW / inkW;
      final scale = fit == PdfPageFit.wholePage
          ? math.min(fillScale, availH / inkH)
          : fillScale;
      final w = page.width * scale;
      final h = page.height * scale;
      final x = margin + (availW - inkW * scale) / 2 - crop.left * w;

      if (paged) {
        final slot = math.max(h + margin * 2, viewport.height);
        final idealY = y + (slot - inkH * scale) / 2 - crop.top * h;
        final pageY = idealY.clamp(y + margin, y + slot - h - margin);
        rects.add(Rect.fromLTWH(x, pageY, w, h));
        y += slot;
      } else {
        rects.add(Rect.fromLTWH(x, y, w, h));
        y += h + (i < pages.length - 1 ? spacing : margin);
      }
    }

    return PdfPageLayout(
      pageLayouts: rects,
      documentSize: Size(viewport.width, math.max(y, viewport.height)),
      margin: margin,
      fitMode: PdfFitMode.fill,
      primaryAxis: Axis.vertical,
    );
  }

  PdfPageLayout _resolveHorizontal(
    PdfPageLayoutContext context,
    double availW,
    double availH,
  ) {
    final pages = context.pages;
    final viewport = context.viewport;
    final rects = <Rect>[];
    var x = 0.0;

    for (final page in pages) {
      final crop = margins.cropForPage(
        page.pageNumber,
        width: page.width,
        height: page.height,
      );
      final inkW = math.max(1.0, page.width * crop.width);
      final inkH = math.max(1.0, page.height * crop.height);
      final scale = math.min(availW / inkW, availH / inkH);
      final w = page.width * scale;
      final h = page.height * scale;
      final y = margin + (availH - inkH * scale) / 2 - crop.top * h;
      final slot = math.max(w + margin * 2, viewport.width);
      final idealX = x + (slot - inkW * scale) / 2 - crop.left * w;
      final pageX = idealX.clamp(x + margin, x + slot - w - margin);
      rects.add(Rect.fromLTWH(pageX, y, w, h));
      x += slot;
    }

    return PdfPageLayout(
      pageLayouts: rects,
      documentSize: Size(math.max(x, viewport.width), viewport.height),
      margin: margin,
      fitMode: PdfFitMode.fill,
      primaryAxis: Axis.horizontal,
    );
  }

  PdfPageLayout _resolveTwoPages(
    PdfPageLayoutContext context,
    double availW,
    double availH,
  ) {
    final pages = context.pages;
    final viewport = context.viewport;
    final paged = context.paged;

    final spreads = <PdfPageRange>[];
    var idx = 0;
    if (coverAlone) {
      spreads.add(const PdfPageRange.single(1));
      idx = 1;
    }
    for (; idx < pages.length; idx += 2) {
      spreads.add(PdfPageRange(idx + 1, math.min(idx + 2, pages.length)));
    }

    final pageLayouts = List<Rect>.filled(pages.length, Rect.zero);
    final spine = viewport.width / 2;
    var y = paged ? 0.0 : margin;

    for (final spread in spreads) {
      final nums = spread.pageNumbers.toList();
      if (nums.length == 1) {
        final page = pages[nums.first - 1];
        final crop = margins.cropForPage(
          page.pageNumber,
          width: page.width,
          height: page.height,
        );
        final halfAvail = math.max(1.0, (availW - margin) / 2);
        final visW = math.max(1.0, page.width * crop.right);
        final inkH = math.max(1.0, page.height * crop.height);
        final fillScale = halfAvail / visW;
        final scale = fit == PdfPageFit.wholePage
            ? math.min(fillScale, availH / inkH)
            : fillScale;
        final w = page.width * scale;
        final h = page.height * scale;
        final slot = paged ? math.max(h + margin * 2, viewport.height) : h;
        final top = paged
            ? (y + (slot - inkH * scale) / 2 - crop.top * h).clamp(
                y + margin,
                y + slot - h - margin,
              )
            : y;
        pageLayouts[page.pageNumber - 1] = Rect.fromLTWH(
          spine + margin / 2,
          top,
          w,
          h,
        );
        y += paged ? slot : h + margin;
      } else {
        final leftPage = pages[nums[0] - 1];
        final rightPage = pages[nums[1] - 1];
        final cropL = margins.cropForPage(
          leftPage.pageNumber,
          width: leftPage.width,
          height: leftPage.height,
        );
        final cropR = margins.cropForPage(
          rightPage.pageNumber,
          width: rightPage.width,
          height: rightPage.height,
        );
        final visW = math.max(
          1.0,
          leftPage.width * (1 - cropL.left) + rightPage.width * cropR.right,
        );
        final visH = math.max(
          1.0,
          math.max(
            leftPage.height * cropL.height,
            rightPage.height * cropR.height,
          ),
        );
        final fillScale = math.max(1.0, availW - margin) / visW;
        final scale = fit == PdfPageFit.wholePage
            ? math.min(fillScale, availH / visH)
            : fillScale;
        final wL = leftPage.width * scale;
        final hL = leftPage.height * scale;
        final wR = rightPage.width * scale;
        final hR = rightPage.height * scale;
        final spreadH = math.max(hL, hR);
        final totalVisW = visW * scale + margin;
        final visLeft = margin + (availW - totalVisW) / 2;
        final leftX = visLeft - cropL.left * wL;
        final rightX = leftX + wL + margin;
        final slot = paged
            ? math.max(spreadH + margin * 2, viewport.height)
            : spreadH;
        final top = paged ? y + (slot - spreadH) / 2 : y;
        pageLayouts[leftPage.pageNumber - 1] = Rect.fromLTWH(
          leftX,
          top + (spreadH - hL) / 2,
          wL,
          hL,
        );
        pageLayouts[rightPage.pageNumber - 1] = Rect.fromLTWH(
          rightX,
          top + (spreadH - hR) / 2,
          wR,
          hR,
        );
        y += paged ? slot : spreadH + margin;
      }
    }

    return PdfPageLayout(
      pageLayouts: pageLayouts,
      documentSize: Size(viewport.width, math.max(y, viewport.height)),
      margin: margin,
      fitMode: PdfFitMode.fill,
      primaryAxis: Axis.vertical,
      spreads: spreads,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PdfTrimmedLayout &&
      other.mode == mode &&
      other.fit == fit &&
      other.coverAlone == coverAlone &&
      other.margins == margins &&
      other.margin == margin &&
      other.spacing == spacing;

  @override
  int get hashCode =>
      Object.hash(mode, fit, coverAlone, margins, margin, spacing);
}

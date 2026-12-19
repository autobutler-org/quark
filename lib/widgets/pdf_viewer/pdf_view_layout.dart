import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The pdfrx layout for [view] (#4903, #4904): pdfrx's own layouts, one per
/// mode, so there is no second PDF renderer.
///
/// - One page lays the pages in a row, one to a screen, when the whole
///   page shows, so a sideways swipe turns it as in a book. Fitted to the
///   page's width it lays them in a column instead, so a tall page scrolls
///   down to its foot before the next one.
/// - Two pages is a [PdfTwoPagesLayout].
/// - Scrolling is one long column.
///
/// When [view.trimMargins] is on and [trim] holds measured ink bounds, pages
/// are scaled and shifted so their ink blocks fill the screen while white
/// borders extend past the viewport edge; outlier pages stay whole.
PdfPageLayoutStrategy pdfLayoutFor(
  PdfViewSettings view, {
  PdfMarginTrim? trim,
}) {
  final activeTrim = view.trimMargins && trim != null && trim.hasAnyTrim
      ? trim
      : null;
  final fitMode = switch (view.fit) {
    PdfPageFit.wholePage => PdfFitMode.fit,
    PdfPageFit.pageWidth => PdfFitMode.fill,
  };
  final onePageAxis = view.fit == PdfPageFit.wholePage
      ? Axis.horizontal
      : Axis.vertical;
  final PdfPageLayoutStrategy onePage = activeTrim != null
      ? PdfTrimmedSequentialLayout(
          scrollDirection: onePageAxis,
          fitMode: fitMode,
          trim: activeTrim,
        )
      : SequentialPagesLayout(scrollDirection: onePageAxis, fitMode: fitMode);
  return switch (view.mode) {
    PdfViewMode.onePage => onePage,
    PdfViewMode.twoPages => PdfTwoPagesLayout(
      coverAlone: view.coverAlone,
      fitMode: fitMode,
      narrow: onePage,
      trim: activeTrim,
    ),
    PdfViewMode.scrolling =>
      activeTrim != null
          ? PdfTrimmedSequentialLayout(fitMode: fitMode, trim: activeTrim)
          : SequentialPagesLayout(fitMode: fitMode),
  };
}

/// The sub-rectangle inside [pageRect] covered by normalized ink [bounds]
/// (#4904), in document layout coordinates.
Rect pdfTrimmedInkRect(Rect pageRect, PdfPageBounds bounds) => Rect.fromLTRB(
  pageRect.left + bounds.left * pageRect.width,
  pageRect.top + bounds.top * pageRect.height,
  pageRect.left + bounds.right * pageRect.width,
  pageRect.top + bounds.bottom * pageRect.height,
);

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

/// A sequential [PdfPageLayoutStrategy] that trims measured white borders
/// using [trim] (#4904).
///
/// Each non-outlier page is scaled by its ink block (`page.width * bounds.width`
/// by `page.height * bounds.height`) rather than its paper size, and shifted on
/// the cross axis so its ink block centers inside the viewport while white
/// borders extend past the clip boundary. Even (left-hand) and odd (right-hand)
/// pages align independently, and outlier pages keep [PdfPageBounds.full] so
/// full-page figures and title pages show whole. Pages never overlap along the
/// primary scroll axis.
@immutable
class PdfTrimmedSequentialLayout extends PdfPageLayoutStrategy {
  /// Creates a trimmed sequential layout.
  const PdfTrimmedSequentialLayout({
    required this.trim,
    this.scrollDirection = Axis.vertical,
    this.spacing = 8.0,
    this.margin = 8.0,
    this.fitMode = PdfFitMode.fill,
    this.crossAxisAlignment = PdfCrossAxisAlignment.center,
  });

  /// Measured per-book margin bounds and outlier page numbers.
  final PdfMarginTrim trim;

  /// The axis pages are laid out and scrolled along.
  final Axis scrollDirection;

  /// Gap between consecutive pages along [scrollDirection].
  final double spacing;

  /// Uniform margin around the trimmed ink region.
  final double margin;

  /// How each page's ink box is sized to the viewport.
  final PdfFitMode fitMode;

  /// How narrower ink boxes align within the cross axis.
  final PdfCrossAxisAlignment crossAxisAlignment;

  @override
  PdfPageLayout resolve(PdfPageLayoutContext context) {
    final pages = context.pages;
    final viewport = context.viewport;
    final paged = context.paged;
    if (pages.isEmpty) {
      return PdfPageLayout(
        pageLayouts: const [],
        documentSize: Size.zero,
        margin: margin,
        fitMode: fitMode,
        primaryAxis: scrollDirection,
      );
    }
    if (viewport.width <= 0 || viewport.height <= 0) {
      return SequentialPagesLayout(
        scrollDirection: scrollDirection,
        spacing: spacing,
        margin: margin,
        fitMode: fitMode,
        crossAxisAlignment: crossAxisAlignment,
      ).resolve(context);
    }

    final isVertical = scrollDirection == Axis.vertical;
    double crossOf(double w, double h) => isVertical ? w : h;
    double mainOf(double w, double h) => isVertical ? h : w;

    final bounds = [
      for (final p in pages)
        trim.trimForPage(p.pageNumber) ?? PdfPageBounds.full,
    ];
    final inkSizes = [
      for (var i = 0; i < pages.length; i++)
        Size(
          pages[i].width * bounds[i].width,
          pages[i].height * bounds[i].height,
        ),
    ];

    var scales = _inkScales(inkSizes, viewport, crossOf, mainOf, margin);
    final referenceScale = _largestPageScale(pages, scales);
    final effectiveMargin = margin * referenceScale;
    final effectiveSpacing = spacing * referenceScale;
    scales = _inkScales(inkSizes, viewport, crossOf, mainOf, effectiveMargin);

    final fullSizes = [
      for (var i = 0; i < pages.length; i++)
        Size(pages[i].width * scales[i], pages[i].height * scales[i]),
    ];
    final scaledInk = [
      for (var i = 0; i < pages.length; i++)
        Size(inkSizes[i].width * scales[i], inkSizes[i].height * scales[i]),
    ];

    var maxInkCross = 0.0;
    for (final s in scaledInk) {
      maxInkCross = math.max(maxInkCross, crossOf(s.width, s.height));
    }
    final viewportCross = crossOf(viewport.width, viewport.height);
    final viewportMain = mainOf(viewport.width, viewport.height);
    final availCross = viewportCross - effectiveMargin * 2;
    final columnCross = switch (fitMode) {
      PdfFitMode.fill || PdfFitMode.fit => math.max(maxInkCross, availCross),
      PdfFitMode.none || PdfFitMode.cover => maxInkCross,
    };
    final slotLength = paged && viewportCross > 0
        ? viewportMain * (columnCross + effectiveMargin * 2) / viewportCross
        : 0.0;

    final rects = <Rect>[];
    var main = paged ? 0.0 : effectiveMargin;
    for (var i = 0; i < pages.length; i++) {
      final full = fullSizes[i];
      final ink = scaledInk[i];
      final b = bounds[i];
      final inkCross = crossOf(ink.width, ink.height);
      final inkCrossStart =
          effectiveMargin +
          switch (crossAxisAlignment) {
            PdfCrossAxisAlignment.start => 0.0,
            PdfCrossAxisAlignment.center => (columnCross - inkCross) / 2,
            PdfCrossAxisAlignment.end => columnCross - inkCross,
          };
      final pageMain = mainOf(full.width, full.height);
      final slot = paged
          ? math.max(pageMain + effectiveMargin * 2, slotLength)
          : 0.0;
      final pageStart = paged ? main + (slot - pageMain) / 2 : main;
      if (isVertical) {
        final pageLeft = inkCrossStart - b.left * full.width;
        rects.add(Rect.fromLTWH(pageLeft, pageStart, full.width, full.height));
      } else {
        final pageTop = inkCrossStart - b.top * full.height;
        rects.add(Rect.fromLTWH(pageStart, pageTop, full.width, full.height));
      }
      if (paged) {
        main += slot;
      } else {
        main += pageMain;
        if (i < pages.length - 1) main += effectiveSpacing;
      }
    }
    if (!paged) main += effectiveMargin;

    final documentSize = isVertical
        ? Size(columnCross + effectiveMargin * 2, main)
        : Size(main, columnCross + effectiveMargin * 2);
    return PdfPageLayout(
      pageLayouts: rects,
      documentSize: documentSize,
      margin: effectiveMargin,
      fitMode: fitMode,
      primaryAxis: scrollDirection,
    );
  }

  double _largestPageScale(List<PdfPage> pages, List<double> scales) {
    var referenceScale = 1.0;
    var maxArea = -1.0;
    for (var i = 0; i < pages.length; i++) {
      final area = pages[i].width * pages[i].height;
      if (area > maxArea) {
        maxArea = area;
        referenceScale = scales[i];
      }
    }
    return referenceScale;
  }

  List<double> _inkScales(
    List<Size> inkSizes,
    Size viewport,
    double Function(double, double) crossOf,
    double Function(double, double) mainOf,
    double effMargin,
  ) {
    final availCross = crossOf(viewport.width, viewport.height) - effMargin * 2;
    final availMain = mainOf(viewport.width, viewport.height) - effMargin * 2;
    switch (fitMode) {
      case PdfFitMode.none:
      case PdfFitMode.cover:
        return List<double>.filled(inkSizes.length, 1.0);
      case PdfFitMode.fill:
        if (availCross <= 0) return List<double>.filled(inkSizes.length, 1.0);
        return [
          for (final s in inkSizes)
            crossOf(s.width, s.height) > 0
                ? availCross / crossOf(s.width, s.height)
                : 1.0,
        ];
      case PdfFitMode.fit:
        if (availCross <= 0 || availMain <= 0) {
          return List<double>.filled(inkSizes.length, 1.0);
        }
        return [
          for (final s in inkSizes)
            crossOf(s.width, s.height) > 0 && mainOf(s.width, s.height) > 0
                ? math.min(
                    availCross / crossOf(s.width, s.height),
                    availMain / mainOf(s.width, s.height),
                  )
                : 1.0,
        ];
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PdfTrimmedSequentialLayout &&
          other.trim == trim &&
          other.scrollDirection == scrollDirection &&
          other.spacing == spacing &&
          other.margin == margin &&
          other.fitMode == fitMode &&
          other.crossAxisAlignment == crossAxisAlignment;

  @override
  int get hashCode => Object.hash(
    trim,
    scrollDirection,
    spacing,
    margin,
    fitMode,
    crossAxisAlignment,
  );
}

/// Two pages side by side, as a printed book opens, on a screen wider than
/// it is tall: pdfrx's [FacingPagesLayout], with the first page on its own
/// when [coverAlone] is set so the pages after it face as printed. On a
/// screen taller than it is wide two pages would each be too small to read,
/// so it lays them out as [narrow] instead, and turning the screen switches
/// between the two with the reader's page kept.
///
/// When [trim] is supplied (#4904), the outer white borders of each spread are
/// cropped off the left and right edges of the screen while keeping the spine
/// non-overlapping and showing outlier pages whole.
@immutable
class PdfTwoPagesLayout extends PdfPageLayoutStrategy {
  /// Creates the layout.
  const PdfTwoPagesLayout({
    required this.coverAlone,
    required this.fitMode,
    required this.narrow,
    this.trim,
  });

  /// Whether the first page stands alone.
  final bool coverAlone;

  /// How each spread is sized to the screen.
  final PdfFitMode fitMode;

  /// The layout on a screen taller than it is wide.
  final PdfPageLayoutStrategy narrow;

  /// Optional margin trim bounds for wide-screen facing spreads (#4904).
  final PdfMarginTrim? trim;

  static const double _margin = 8.0;

  @override
  PdfPageLayout resolve(PdfPageLayoutContext context) {
    final viewport = context.viewport;
    if (viewport.width <= viewport.height) {
      return narrow.resolve(context);
    }
    final activeTrim = trim;
    if (activeTrim == null || !activeTrim.hasAnyTrim) {
      return FacingPagesLayout(
        coverPage: coverAlone,
        fitMode: fitMode,
      ).resolve(context);
    }
    return _resolveTrimmedFacing(context, activeTrim);
  }

  PdfPageLayout _resolveTrimmedFacing(
    PdfPageLayoutContext context,
    PdfMarginTrim activeTrim,
  ) {
    final pages = context.pages;
    final viewport = context.viewport;
    final paged = context.paged;
    if (pages.isEmpty) {
      return PdfPageLayout(
        pageLayouts: const [],
        documentSize: Size.zero,
        margin: _margin,
      );
    }
    final availWidth = viewport.width - _margin * 2;
    final availHeight = viewport.height - _margin * 2;
    if (availWidth <= 0 || availHeight <= 0) {
      return FacingPagesLayout(
        coverPage: coverAlone,
        fitMode: fitMode,
      ).resolve(context);
    }

    final spreads = <PdfPageRange>[];
    var i = 0;
    if (coverAlone) {
      spreads.add(const PdfPageRange.single(1));
      i = 1;
    }
    for (; i < pages.length; i += 2) {
      spreads.add(PdfPageRange(i + 1, math.min(i + 2, pages.length)));
    }

    final docWidth = viewport.width;
    final slotLength = paged && viewport.width > 0
        ? viewport.height * docWidth / viewport.width
        : 0.0;
    final pageLayouts = List<Rect>.filled(pages.length, Rect.zero);
    var y = paged ? 0.0 : _margin;

    for (final spread in spreads) {
      final nums = spread.pageNumbers.toList();
      if (nums.length == 2) {
        final leftPage = pages[nums[0] - 1];
        final rightPage = pages[nums[1] - 1];
        final bL = activeTrim.trimForPage(nums[0]) ?? PdfPageBounds.full;
        final bR = activeTrim.trimForPage(nums[1]) ?? PdfPageBounds.full;
        // Crop outer left/right borders off the viewport edges while keeping
        // the inner gutter non-overlapping across the spine.
        final visibleW =
            leftPage.width * (1.0 - bL.left) + rightPage.width * bR.right;
        final visibleH = math.max(
          leftPage.height * bL.height,
          rightPage.height * bR.height,
        );
        final fillScale = visibleW > 0
            ? (availWidth - _margin) / visibleW
            : 1.0;
        final scale = fitMode == PdfFitMode.fit && visibleH > 0
            ? math.min(fillScale, availHeight / visibleH)
            : fillScale;
        final lw = leftPage.width * scale;
        final lh = leftPage.height * scale;
        final rw = rightPage.width * scale;
        final rh = rightPage.height * scale;
        final spreadH = math.max(lh, rh);
        final slot = paged
            ? math.max(spreadH + _margin * 2, slotLength)
            : spreadH;
        final top = paged ? y + (slot - spreadH) / 2 : y;
        final shownW = visibleW * scale + _margin;
        final shownLeft = _margin + (availWidth - shownW) / 2;
        final leftX = shownLeft - bL.left * lw;
        final rightX = leftX + lw + _margin;
        pageLayouts[nums[0] - 1] = Rect.fromLTWH(
          leftX,
          top + (spreadH - lh) / 2,
          lw,
          lh,
        );
        pageLayouts[nums[1] - 1] = Rect.fromLTWH(
          rightX,
          top + (spreadH - rh) / 2,
          rw,
          rh,
        );
        y += paged ? slot : spreadH + _margin;
      } else {
        final n = nums.single;
        final page = pages[n - 1];
        final b = activeTrim.trimForPage(n) ?? PdfPageBounds.full;
        final inkW = page.width * b.width;
        final inkH = page.height * b.height;
        final maxSingleW = (availWidth - _margin) / 2;
        final fillScale = inkW > 0 ? maxSingleW / inkW : 1.0;
        final scale = fitMode == PdfFitMode.fit && inkH > 0
            ? math.min(fillScale, availHeight / inkH)
            : fillScale;
        final w = page.width * scale;
        final h = page.height * scale;
        final slot = paged ? math.max(h + _margin * 2, slotLength) : h;
        final top = paged ? y + (slot - h) / 2 : y;
        final inkLeft = _margin + (availWidth - inkW * scale) / 2;
        pageLayouts[n - 1] = Rect.fromLTWH(inkLeft - b.left * w, top, w, h);
        y += paged ? slot : h + _margin;
      }
    }

    return PdfPageLayout(
      pageLayouts: pageLayouts,
      documentSize: Size(docWidth, y),
      margin: _margin,
      fitMode: fitMode,
      primaryAxis: Axis.vertical,
      spreads: spreads,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PdfTwoPagesLayout &&
      other.coverAlone == coverAlone &&
      other.fitMode == fitMode &&
      other.narrow == narrow &&
      other.trim == trim;

  @override
  int get hashCode => Object.hash(coverAlone, fitMode, narrow, trim);
}

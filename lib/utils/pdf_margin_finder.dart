import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

import 'package:pdfrx/pdfrx.dart';
import 'package:quark/models/pdf_margin_bounds.dart';
import 'package:quark/utils/book_reader_config.dart';

/// Finds where the ink sits on low-resolution PDF page renders (#4904),
/// separately for odd (right-hand) and even (left-hand) pages, so the reader
/// can zoom past empty white borders without cutting off real content.
///
/// The pixel analysis is pure Dart over BGRA8888 buffers (what `PdfImage`
/// produces) and ignores isolated stray specks and blank pages.
abstract final class PdfMarginFinder {
  /// Finds the normalized `[0, 1]` bounding box of real ink in [bgraPixels],
  /// an image [width] by [height] pixels in BGRA8888 order.
  ///
  /// Returns null when the page is blank or holds only tiny isolated specks.
  static Rect? findPageInkBounds(
    Uint8List bgraPixels, {
    required int width,
    required int height,
  }) {
    final total = width * height;
    if (width <= 0 || height <= 0 || bgraPixels.length < total * 4) return null;

    final paperLuma = _borderPaperLuminance(bgraPixels, width, height);
    final inkThreshold = paperLuma - BookReaderConfig.pdfTrimInkContrast;

    final ink = Uint8List(total);
    var inkCount = 0;
    for (var i = 0; i < total; i++) {
      final off = i * 4;
      if (bgraPixels[off + 3] < 128) continue;
      final b = bgraPixels[off];
      final g = bgraPixels[off + 1];
      final r = bgraPixels[off + 2];
      final luma = (77 * r + 150 * g + 29 * b) >> 8;
      if (luma < inkThreshold) {
        ink[i] = 1;
        inkCount++;
      }
    }
    if (inkCount == 0) return null;

    final gap =
        (math.min(width, height) * BookReaderConfig.pdfTrimMergeGapFraction)
            .round()
            .clamp(2, 5);
    final minPixels = (total * BookReaderConfig.pdfTrimSpeckAreaFraction)
        .round()
        .clamp(10, 32);

    final visited = Uint8List(total);
    final queue = Int32List(total);
    var bestMinX = width;
    var bestMinY = height;
    var bestMaxX = -1;
    var bestMaxY = -1;

    for (var start = 0; start < total; start++) {
      if (ink[start] == 0 || visited[start] != 0) continue;
      var head = 0;
      var tail = 0;
      queue[tail++] = start;
      visited[start] = 1;

      var minX = start % width;
      var maxX = minX;
      var minY = start ~/ width;
      var maxY = minY;

      while (head < tail) {
        final idx = queue[head++];
        final x = idx % width;
        final y = idx ~/ width;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;

        final y0 = math.max(0, y - gap);
        final y1 = math.min(height - 1, y + gap);
        final x0 = math.max(0, x - gap);
        final x1 = math.min(width - 1, x + gap);
        for (var ny = y0; ny <= y1; ny++) {
          final row = ny * width;
          for (var nx = x0; nx <= x1; nx++) {
            final ni = row + nx;
            if (ink[ni] != 0 && visited[ni] == 0) {
              visited[ni] = 1;
              queue[tail++] = ni;
            }
          }
        }
      }

      if (tail >= minPixels) {
        if (minX < bestMinX) bestMinX = minX;
        if (minY < bestMinY) bestMinY = minY;
        if (maxX > bestMaxX) bestMaxX = maxX;
        if (maxY > bestMaxY) bestMaxY = maxY;
      }
    }

    if (bestMaxX < bestMinX || bestMaxY < bestMinY) return null;
    return Rect.fromLTRB(
      bestMinX / width,
      bestMinY / height,
      (bestMaxX + 1) / width,
      (bestMaxY + 1) / height,
    );
  }

  /// Median luminance of the outer 1-pixel border, clamped so a dark
  /// full-bleed page is still treated as ink on paper.
  static int _borderPaperLuminance(Uint8List bgra, int width, int height) {
    final hist = Int32List(256);
    var count = 0;
    void sample(int x, int y) {
      final off = (y * width + x) * 4;
      if (bgra[off + 3] < 128) return;
      final luma =
          (77 * bgra[off + 2] + 150 * bgra[off + 1] + 29 * bgra[off]) >> 8;
      hist[luma]++;
      count++;
    }

    for (var x = 0; x < width; x++) {
      sample(x, 0);
      if (height > 1) sample(x, height - 1);
    }
    for (var y = 1; y < height - 1; y++) {
      sample(0, y);
      if (width > 1) sample(width - 1, y);
    }
    if (count == 0) return 255;
    final mid = count ~/ 2;
    var seen = 0;
    for (var l = 0; l < 256; l++) {
      seen += hist[l];
      if (seen > mid) {
        return l.clamp(BookReaderConfig.pdfTrimMinPaperLuminance, 255);
      }
    }
    return 255;
  }

  /// Which 1-based pages to sample for a PDF of [pageCount] pages, balanced
  /// between odd (right-hand) and even (left-hand) pages.
  ///
  /// For a longer PDF, skips the first and last pages (often a cover or
  /// back matter) and samples evenly across the interior.
  static List<int> samplePageNumbers(
    int pageCount, {
    int maxSamples = BookReaderConfig.pdfTrimSamplePages,
  }) {
    if (pageCount <= 0 || maxSamples <= 0) return const [];
    if (pageCount <= maxSamples) {
      return [for (var p = 1; p <= pageCount; p++) p];
    }
    final first = pageCount > maxSamples + 2 ? 2 : 1;
    final last = pageCount > maxSamples + 2 ? pageCount - 1 : pageCount;
    final odds = [
      for (var p = first; p <= last; p++)
        if (p.isOdd) p,
    ];
    final evens = [
      for (var p = first; p <= last; p++)
        if (p.isEven) p,
    ];
    final perSide = math.max(1, maxSamples ~/ 2);
    final picked = <int>{
      ..._pickEvenly(odds, perSide),
      ..._pickEvenly(evens, perSide),
    };
    return picked.toList()..sort();
  }

  static List<int> _pickEvenly(List<int> items, int count) {
    if (items.length <= count) return items;
    if (count == 1) return [items[items.length ~/ 2]];
    return [
      for (var i = 0; i < count; i++)
        items[((i * (items.length - 1)) / (count - 1)).round()],
    ];
  }

  /// Robust crop box across [bounds], dropping the most extreme
  /// [BookReaderConfig.pdfTrimOutlierQuantile] on each edge so a single page
  /// with a stray mark or figure does not ruin the crop.
  ///
  /// Adds [BookReaderConfig.pdfTrimPadding] breathing room and returns null
  /// when the margin saved is smaller than [BookReaderConfig.pdfTrimMinSaving].
  static Rect? robustMarginBound(List<Rect> bounds) {
    if (bounds.isEmpty) return null;
    final lefts = [for (final r in bounds) r.left]..sort();
    final tops = [for (final r in bounds) r.top]..sort();
    final rights = [for (final r in bounds) r.right]..sort();
    final bottoms = [for (final r in bounds) r.bottom]..sort();
    final n = bounds.length;
    final drop = (n * BookReaderConfig.pdfTrimOutlierQuantile).floor();
    final lo = drop.clamp(0, n - 1);
    final hi = (n - 1 - drop).clamp(0, n - 1);
    const pad = BookReaderConfig.pdfTrimPadding;
    final left = (lefts[lo] - pad).clamp(0.0, 1.0);
    final top = (tops[lo] - pad).clamp(0.0, 1.0);
    final right = (rights[hi] + pad).clamp(0.0, 1.0);
    final bottom = (bottoms[hi] + pad).clamp(0.0, 1.0);
    if (right <= left || bottom <= top) return null;
    final savedWidth = 1.0 - (right - left);
    final savedHeight = 1.0 - (bottom - top);
    if (savedWidth < BookReaderConfig.pdfTrimMinSaving &&
        savedHeight < BookReaderConfig.pdfTrimMinSaving) {
      return null;
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  /// Combines per-page ink bounds and sizes into book-level [PdfMarginBounds],
  /// separately for odd and even pages, and marks sampled outlier pages.
  ///
  /// Pages in [excludedFromSample] (such as page 1, a likely cover or title
  /// page, in a multi-page book) are still checked for outlier status without
  /// skewing the book's typical crop.
  static PdfMarginBounds computeBookMarginBounds({
    required Map<int, Rect?> pageInkBounds,
    required Map<int, Size> pageSizes,
    Set<int> excludedFromSample = const {},
  }) {
    final aspects = <double>[];
    for (final entry in pageSizes.entries) {
      if (excludedFromSample.contains(entry.key)) continue;
      final size = entry.value;
      if (size.width > 0 && size.height > 0) {
        aspects.add(size.width / size.height);
      }
    }
    if (aspects.isEmpty) {
      for (final size in pageSizes.values) {
        if (size.width > 0 && size.height > 0) {
          aspects.add(size.width / size.height);
        }
      }
    }
    aspects.sort();
    final medianAspect = aspects.isEmpty ? null : aspects[aspects.length ~/ 2];

    bool aspectMatches(int pageNumber) {
      if (medianAspect == null) return true;
      final size = pageSizes[pageNumber];
      if (size == null || size.width <= 0 || size.height <= 0) return true;
      final aspect = size.width / size.height;
      return (aspect - medianAspect).abs() / medianAspect <=
          BookReaderConfig.pdfTrimOutlierAspectRatio;
    }

    final oddRects = <Rect>[];
    final evenRects = <Rect>[];
    for (final entry in pageInkBounds.entries) {
      final pageNumber = entry.key;
      final rect = entry.value;
      if (rect == null ||
          excludedFromSample.contains(pageNumber) ||
          !aspectMatches(pageNumber)) {
        continue;
      }
      if (pageNumber.isOdd) {
        oddRects.add(rect);
      } else {
        evenRects.add(rect);
      }
    }

    final preliminary = PdfMarginBounds(
      odd: robustMarginBound(oddRects),
      even: robustMarginBound(evenRects),
      medianAspect: medianAspect,
    );

    final outliers = <int>{};
    for (final entry in pageInkBounds.entries) {
      final pageNumber = entry.key;
      final size = pageSizes[pageNumber] ?? Size.zero;
      if (preliminary.isOutlier(
        pageNumber: pageNumber,
        pageInk: entry.value,
        width: size.width,
        height: size.height,
      )) {
        outliers.add(pageNumber);
      }
    }
    return PdfMarginBounds(
      odd: preliminary.odd,
      even: preliminary.even,
      medianAspect: preliminary.medianAspect,
      outliers: Set.unmodifiable(outliers),
    );
  }

  /// Renders a low-resolution image of [page] at low priority and returns its
  /// ink bounds, or null when blank, cancelled, or unavailable.
  static Future<Rect?> measurePage(
    PdfPage page, {
    PdfPageRenderCancellationToken? cancellationToken,
  }) async {
    if (page.width <= 0 || page.height <= 0) return null;
    final scale = BookReaderConfig.pdfTrimRenderWidth / page.width;
    final renderW = BookReaderConfig.pdfTrimRenderWidth;
    final renderH = math.max(1, (page.height * scale).round());
    final image = await page.render(
      width: renderW,
      height: renderH,
      fullWidth: renderW.toDouble(),
      fullHeight: renderH.toDouble(),
      backgroundColor: 0xFFFFFFFF,
      cancellationToken: cancellationToken,
      priority: PdfPageRenderPriority.low,
    );
    if (image == null) return null;
    try {
      return findPageInkBounds(
        image.pixels,
        width: image.width,
        height: image.height,
      );
    } finally {
      image.dispose();
    }
  }

  /// Measures margins across a sample of [document]'s pages using low-priority
  /// low-resolution renders, stopping early if [isCanceled] returns true.
  static Future<PdfMarginBounds?> measureDocument(
    PdfDocument document, {
    bool Function()? isCanceled,
    void Function(PdfPageRenderCancellationToken? token)? onActiveToken,
  }) async {
    final pages = document.pages;
    if (pages.isEmpty) return const PdfMarginBounds();
    final sample = samplePageNumbers(pages.length);
    final checkCoverSeparately = !sample.contains(1);
    final toMeasure = [if (checkCoverSeparately) 1, ...sample];

    final inkBounds = <int, Rect?>{};
    final sizes = <int, Size>{
      for (final page in pages) page.pageNumber: Size(page.width, page.height),
    };

    for (final pageNumber in toMeasure) {
      if (isCanceled?.call() == true) return null;
      final page = pages[pageNumber - 1];
      final token = page.createCancellationToken();
      onActiveToken?.call(token);
      try {
        inkBounds[pageNumber] = await measurePage(
          page,
          cancellationToken: token,
        );
      } finally {
        onActiveToken?.call(null);
      }
      if (isCanceled?.call() == true) return null;
    }

    return computeBookMarginBounds(
      pageInkBounds: inkBounds,
      pageSizes: sizes,
      excludedFromSample: checkCoverSeparately ? const {1} : const {},
    );
  }
}

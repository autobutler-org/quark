import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/utils/book_reader_config.dart';

/// Byte ordering of a 4-byte-per-pixel raster buffer passed to [findInkBounds].
enum PdfPixelFormat {
  /// Red, green, blue, alpha (standard Flutter / synthetic image order).
  rgba,

  /// Blue, green, red, alpha (the BGRA8888 order `pdfrx`'s `PdfImage.pixels`
  /// produces).
  bgra,
}

/// Normalized `[0.0, 1.0]` bounding box of the ink on a PDF page (#4904).
///
/// `left` and `right` run from `0` (left paper edge) to `1` (right paper edge);
/// `top` and `bottom` run from `0` (top paper edge) to `1` (bottom paper edge).
@immutable
class PdfPageBounds {
  /// Creates normalized page ink bounds.
  const PdfPageBounds({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  /// Reads bounds written by [toJson], or returns null if malformed.
  static PdfPageBounds? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final l = _finiteUnit(raw['l']);
    final t = _finiteUnit(raw['t']);
    final r = _finiteUnit(raw['r']);
    final b = _finiteUnit(raw['b']);
    if (l == null || t == null || r == null || b == null) return null;
    if (r <= l || b <= t) return null;
    return PdfPageBounds(left: l, top: t, right: r, bottom: b);
  }

  static double? _finiteUnit(Object? value) {
    if (value is! num) return null;
    final d = value.toDouble();
    return d.isFinite && d >= 0.0 && d <= 1.0 ? d : null;
  }

  /// The full untrimmed page `[0, 0, 1, 1]`.
  static const PdfPageBounds full = PdfPageBounds(
    left: 0,
    top: 0,
    right: 1,
    bottom: 1,
  );

  final double left;
  final double top;
  final double right;
  final double bottom;

  /// Width as a fraction of the full page (`0..1`).
  double get width => (right - left).clamp(0.0, 1.0);

  /// Height as a fraction of the full page (`0..1`).
  double get height => (bottom - top).clamp(0.0, 1.0);

  /// Whether this box trims away at least [minTrimFraction] horizontally or
  /// vertically.
  bool trimsMeaningfully([
    double minTrimFraction = BookReaderConfig.pdfMarginMinTrimFraction,
  ]) => (1.0 - width) >= minTrimFraction || (1.0 - height) >= minTrimFraction;

  /// Whether any margin is trimmed compared to [full].
  bool get hasTrim => left > 0 || top > 0 || right < 1 || bottom < 1;

  /// Expands every edge outward by [padding], clamped to `[0.0, 1.0]`.
  PdfPageBounds padded(double padding) => PdfPageBounds(
    left: (left - padding).clamp(0.0, 1.0),
    top: (top - padding).clamp(0.0, 1.0),
    right: (right + padding).clamp(0.0, 1.0),
    bottom: (bottom + padding).clamp(0.0, 1.0),
  );

  /// Encodes these bounds as compact JSON for [fromJson].
  Map<String, double> toJson() => {
    'l': _round4(left),
    't': _round4(top),
    'r': _round4(right),
    'b': _round4(bottom),
  };

  static double _round4(double v) => (v * 10000).round() / 10000;

  @override
  bool operator ==(Object other) =>
      other is PdfPageBounds &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() =>
      'PdfPageBounds(left: $left, top: $top, right: $right, bottom: $bottom)';
}

/// Robust per-book PDF margin trim measurements (#4904): separate ink bounds
/// for right-hand ([odd]) and left-hand ([even]) pages, plus the 1-based page
/// numbers of [outlierPages] (full-page figures, covers, title pages) that
/// should be shown whole.
///
/// Measured once per book from low-resolution sample renders and cached on this
/// device.
@immutable
class PdfMarginTrim {
  /// Creates trim bounds for a book.
  PdfMarginTrim({this.odd, this.even, Set<int> outlierPages = const {}})
    : outlierPages = Set<int>.unmodifiable(outlierPages);

  /// Reads a trim record stored by [toJson], or returns null if unreadable.
  static PdfMarginTrim? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final odd = PdfPageBounds.fromJson(raw['odd']);
    final even = PdfPageBounds.fromJson(raw['even']);
    final rawOutliers = raw['outliers'];
    final outliers = <int>{};
    if (rawOutliers is List) {
      for (final item in rawOutliers) {
        if (item is int && item >= 1) outliers.add(item);
      }
    }
    return PdfMarginTrim(odd: odd, even: even, outlierPages: outliers);
  }

  /// No trimming on any side.
  static final PdfMarginTrim none = PdfMarginTrim();

  /// Trim bounds for odd (right-hand / recto) pages: 1, 3, 5, …
  final PdfPageBounds? odd;

  /// Trim bounds for even (left-hand / verso) pages: 2, 4, 6, …
  final PdfPageBounds? even;

  /// 1-based page numbers whose ink differs materially from the book's bounds
  /// and must be shown whole.
  final Set<int> outlierPages;

  /// Whether either side has a meaningful margin trim.
  bool get hasAnyTrim => (odd?.hasTrim ?? false) || (even?.hasTrim ?? false);

  /// The robust book trim bounds for [pageNumber] (1-based) before outlier
  /// checks, or null if that side has no trim.
  PdfPageBounds? sideBoundsForPage(int pageNumber) =>
      pageNumber.isEven ? even : odd;

  /// The trim bounds to apply to [pageNumber] (1-based), or null if the page
  /// should be shown whole (not trimmed, known outlier, or [measuredPageBounds]
  /// identifies it as an outlier).
  PdfPageBounds? trimForPage(
    int pageNumber, {
    PdfPageBounds? measuredPageBounds,
  }) {
    if (outlierPages.contains(pageNumber)) return null;
    final bookBounds = sideBoundsForPage(pageNumber);
    if (bookBounds == null || !bookBounds.hasTrim) return null;
    if (measuredPageBounds != null &&
        isOutlierPage(measuredPageBounds, bookBounds)) {
      return null;
    }
    return bookBounds;
  }

  /// A copy with [pageNumber] recorded in [outlierPages].
  PdfMarginTrim withOutlier(int pageNumber) {
    if (outlierPages.contains(pageNumber)) return this;
    return PdfMarginTrim(
      odd: odd,
      even: even,
      outlierPages: {...outlierPages, pageNumber},
    );
  }

  /// Encodes this trim record as JSON for on-device caching.
  Map<String, Object?> toJson() => {
    if (odd != null) 'odd': odd!.toJson(),
    if (even != null) 'even': even!.toJson(),
    if (outlierPages.isNotEmpty) 'outliers': (outlierPages.toList()..sort()),
  };

  @override
  bool operator ==(Object other) =>
      other is PdfMarginTrim &&
      other.odd == odd &&
      other.even == even &&
      setEquals(other.outlierPages, outlierPages);

  @override
  int get hashCode =>
      Object.hash(odd, even, Object.hashAllUnordered(outlierPages));

  @override
  String toString() =>
      'PdfMarginTrim(odd: $odd, even: $even, outliers: $outlierPages)';
}

/// Finds the normalized ink bounding box of a single rendered page image
/// (#4904), completely independent of `pdfrx`.
///
/// Scans [pixels] (`width * height * 4` bytes in [format]) for opaque pixels
/// darker than [luminanceThreshold] (Rec. 709 luma). Returns `null` for an
/// invalid buffer or a blank page (fewer ink pixels than [blankInkFraction] of
/// the image).
///
/// Uses cumulative ink quantiles ([edgeInkQuantile] from each of the four
/// edges) over the column and row ink histograms so a stray speck in a white
/// margin does not pull the ink bounds out toward the paper edge.
PdfPageBounds? findInkBounds(
  Uint8List pixels, {
  required int width,
  required int height,
  PdfPixelFormat format = PdfPixelFormat.rgba,
  double luminanceThreshold = BookReaderConfig.pdfMarginInkLuminanceThreshold,
  int minAlpha = BookReaderConfig.pdfMarginMinAlpha,
  double blankInkFraction = BookReaderConfig.pdfMarginBlankInkFraction,
  double edgeInkQuantile = BookReaderConfig.pdfMarginEdgeInkQuantile,
}) {
  if (width <= 0 || height <= 0) return null;
  final pixelCount = width * height;
  if (pixels.length < pixelCount * 4) return null;

  final colInk = Int32List(width);
  final rowInk = Int32List(height);
  final lumaCutoff = luminanceThreshold * 255.0;
  final rOffset = format == PdfPixelFormat.rgba ? 0 : 2;
  final bOffset = format == PdfPixelFormat.rgba ? 2 : 0;

  var totalInk = 0;
  var offset = 0;
  for (var y = 0; y < height; y++) {
    var rowCount = 0;
    for (var x = 0; x < width; x++) {
      final a = pixels[offset + 3];
      if (a >= minAlpha) {
        final r = pixels[offset + rOffset];
        final g = pixels[offset + 1];
        final b = pixels[offset + bOffset];
        // Rec. 709 relative luminance in [0, 255].
        final luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        if (luma < lumaCutoff) {
          colInk[x]++;
          rowCount++;
        }
      }
      offset += 4;
    }
    rowInk[y] = rowCount;
    totalInk += rowCount;
  }

  if (totalInk == 0 || totalInk / pixelCount < blankInkFraction) {
    return null;
  }

  final skip = (totalInk * edgeInkQuantile).floor();

  var left = 0;
  var seen = 0;
  for (var x = 0; x < width; x++) {
    seen += colInk[x];
    if (seen > skip) {
      left = x;
      break;
    }
  }

  var right = width - 1;
  seen = 0;
  for (var x = width - 1; x >= 0; x--) {
    seen += colInk[x];
    if (seen > skip) {
      right = x;
      break;
    }
  }

  var top = 0;
  seen = 0;
  for (var y = 0; y < height; y++) {
    seen += rowInk[y];
    if (seen > skip) {
      top = y;
      break;
    }
  }

  var bottom = height - 1;
  seen = 0;
  for (var y = height - 1; y >= 0; y--) {
    seen += rowInk[y];
    if (seen > skip) {
      bottom = y;
      break;
    }
  }

  if (right < left || bottom < top) return null;

  return PdfPageBounds(
    left: left / width,
    top: top / height,
    right: (right + 1) / width,
    bottom: (bottom + 1) / height,
  );
}

/// Whether a page with [pageBounds] differs enough from the book's robust
/// [bookBounds] that it should be shown whole rather than trimmed (#4904).
///
/// Returns true for:
/// - a blank page (`pageBounds == null`),
/// - a page whose ink overflows [bookBounds] by more than [overflowTolerance]
///   on any edge (such as a full-page figure, chart, or cover), or
/// - a sparse page whose ink width and height are both smaller than
///   [minSizeRatio] of [bookBounds] (such as a title page or epigraph).
bool isOutlierPage(
  PdfPageBounds? pageBounds,
  PdfPageBounds bookBounds, {
  double overflowTolerance = BookReaderConfig.pdfMarginOutlierOverflow,
  double minSizeRatio = BookReaderConfig.pdfMarginOutlierMinRatio,
}) {
  if (pageBounds == null) return true;
  if (bookBounds.left - pageBounds.left > overflowTolerance ||
      pageBounds.right - bookBounds.right > overflowTolerance ||
      bookBounds.top - pageBounds.top > overflowTolerance ||
      pageBounds.bottom - bookBounds.bottom > overflowTolerance) {
    return true;
  }
  if (bookBounds.width > 0 &&
      bookBounds.height > 0 &&
      pageBounds.width < bookBounds.width * minSizeRatio &&
      pageBounds.height < bookBounds.height * minSizeRatio) {
    return true;
  }
  return false;
}

/// Picks up to [maxSamples] 1-based page numbers to sample across a PDF of
/// [pageCount] pages (#4904).
///
/// Short PDFs sample every page. Longer PDFs sample evenly spaced facing pairs
/// across the interior (`2..pageCount - 1`) so left-hand (even) and right-hand
/// (odd) pages are measured equally without letting a front cover dominate.
List<int> selectPdfMarginSamplePages(
  int pageCount, {
  int maxSamples = BookReaderConfig.pdfMarginSamplePages,
}) {
  if (pageCount <= 0 || maxSamples <= 0) return const [];
  if (pageCount <= maxSamples) {
    return [for (var p = 1; p <= pageCount; p++) p];
  }
  final pairs = math.max(1, maxSamples ~/ 2);
  // Start after page 1 (often a cover/title page) when enough interior pages
  // exist.
  final first = 2;
  final lastStart = pageCount - 1;
  final picked = <int>{};
  for (var i = 0; i < pairs; i++) {
    final t = pairs == 1 ? 0.5 : i / (pairs - 1);
    var p = (first + t * (lastStart - first)).round();
    if (p.isOdd && p > first) p--;
    p = p.clamp(1, pageCount - 1);
    picked
      ..add(p)
      ..add(p + 1);
  }
  return picked.toList()..sort();
}

/// Combines per-page ink bounds ([sampledBounds], keyed by 1-based page number)
/// into robust [PdfMarginTrim] bounds for odd and even pages, plus detected
/// outlier pages among the sample (#4904).
PdfMarginTrim aggregatePdfMarginTrim(
  Map<int, PdfPageBounds?> sampledBounds, {
  double sampleQuantile = BookReaderConfig.pdfMarginSampleQuantile,
  double padding = BookReaderConfig.pdfMarginTrimPadding,
  double minTrimFraction = BookReaderConfig.pdfMarginMinTrimFraction,
  double outlierOverflow = BookReaderConfig.pdfMarginOutlierOverflow,
  double outlierMinRatio = BookReaderConfig.pdfMarginOutlierMinRatio,
}) {
  final oddSamples = <PdfPageBounds>[];
  final evenSamples = <PdfPageBounds>[];
  for (final entry in sampledBounds.entries) {
    final bounds = entry.value;
    if (bounds == null) continue;
    if (entry.key.isEven) {
      evenSamples.add(bounds);
    } else {
      oddSamples.add(bounds);
    }
  }

  PdfPageBounds? robustSide(List<PdfPageBounds> samples) {
    if (samples.isEmpty) return null;
    final left = _quantile(samples.map((b) => b.left), sampleQuantile);
    final top = _quantile(samples.map((b) => b.top), sampleQuantile);
    final right = _quantile(samples.map((b) => b.right), 1.0 - sampleQuantile);
    final bottom = _quantile(
      samples.map((b) => b.bottom),
      1.0 - sampleQuantile,
    );
    if (right <= left || bottom <= top) return null;
    final box = PdfPageBounds(
      left: left,
      top: top,
      right: right,
      bottom: bottom,
    ).padded(padding);
    return box.trimsMeaningfully(minTrimFraction) ? box : null;
  }

  final oddTrim = robustSide(oddSamples);
  final evenTrim = robustSide(evenSamples);

  final outliers = <int>{};
  for (final entry in sampledBounds.entries) {
    final side = entry.key.isEven ? evenTrim : oddTrim;
    if (side == null) continue;
    if (entry.value != null &&
        isOutlierPage(
          entry.value,
          side,
          overflowTolerance: outlierOverflow,
          minSizeRatio: outlierMinRatio,
        )) {
      outliers.add(entry.key);
    }
  }

  return PdfMarginTrim(odd: oddTrim, even: evenTrim, outlierPages: outliers);
}

double _quantile(Iterable<double> values, double q) {
  final sorted = values.toList()..sort();
  if (sorted.length == 1) return sorted.first;
  final clamped = q.clamp(0.0, 1.0);
  // Pick symmetrically from the outer tail: round(n * q) for lower tail,
  // n - 1 - round(n * (1 - q)) for upper tail, so 1-2 page samples stay
  // conservative while 3+ page samples discard an extreme cover or figure.
  final index = clamped <= 0.5
      ? (sorted.length * clamped).round().clamp(0, sorted.length - 1)
      : (sorted.length - 1 - (sorted.length * (1.0 - clamped)).round()).clamp(
          0,
          sorted.length - 1,
        );
  return sorted[index];
}

import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:quark/utils/book_reader_config.dart';

/// Measured ink bounds for one PDF (#4904), kept on this device so the book
/// is only measured once.
///
/// [odd] and [even] hold normalized `[0, 1]` crop boxes for right-hand
/// (odd-numbered) and left-hand (even-numbered) pages; null means that side
/// has no margin worth trimming. [outliers] lists 1-based page numbers known
/// to differ substantially from the rest (such as a full-page figure or a
/// title page), which are shown whole.
@immutable
class PdfMarginBounds {
  /// Creates margin bounds for one PDF.
  const PdfMarginBounds({
    this.odd,
    this.even,
    this.medianAspect,
    this.outliers = const {},
  });

  /// Reads bounds stored by [toJson], returning null when [json] is not a
  /// valid bounds entry.
  static PdfMarginBounds? fromJson(Map<String, Object?> json) {
    Rect? parseRect(Object? raw) {
      if (raw is! List || raw.length != 4) return null;
      final nums = <double>[];
      for (final item in raw) {
        if (item is! num || !item.isFinite) return null;
        nums.add(item.toDouble().clamp(0.0, 1.0));
      }
      if (nums[2] <= nums[0] || nums[3] <= nums[1]) return null;
      return Rect.fromLTRB(nums[0], nums[1], nums[2], nums[3]);
    }

    final aspectRaw = json['aspect'];
    final aspect = aspectRaw is num && aspectRaw.isFinite && aspectRaw > 0
        ? aspectRaw.toDouble()
        : null;
    final outliersRaw = json['outliers'];
    final outliers = <int>{};
    if (outliersRaw is List) {
      for (final item in outliersRaw) {
        if (item is int && item >= 1) outliers.add(item);
      }
    }
    return PdfMarginBounds(
      odd: parseRect(json['odd']),
      even: parseRect(json['even']),
      medianAspect: aspect,
      outliers: Set.unmodifiable(outliers),
    );
  }

  /// The full, untrimmed page in normalized coordinates.
  static const Rect fullPage = Rect.fromLTWH(0, 0, 1, 1);

  /// Normalized ink crop for odd (right-hand) pages, or null when untrimmed.
  final Rect? odd;

  /// Normalized ink crop for even (left-hand) pages, or null when untrimmed.
  final Rect? even;

  /// Median width-to-height ratio of the book's pages, used to spot pages
  /// whose shape differs from the rest (such as a landscape foldout).
  final double? medianAspect;

  /// 1-based page numbers known to differ from the rest and shown whole.
  final Set<int> outliers;

  /// Whether at least one side of the book has margins worth trimming.
  bool get hasTrim => odd != null || even != null;

  /// The crop rect for [pageNumber] (1-based) of size [width] by [height],
  /// or [fullPage] when that page is an outlier or has no trim.
  Rect cropForPage(
    int pageNumber, {
    required double width,
    required double height,
  }) {
    if (outliers.contains(pageNumber)) return fullPage;
    if (_aspectDiffers(width, height)) return fullPage;
    return (pageNumber.isOdd ? odd : even) ?? fullPage;
  }

  /// Whether a page with ink bounds [pageInk] and size [width] by [height]
  /// differs enough from the book's typical crop that it should be shown
  /// whole.
  bool isOutlier({
    required int pageNumber,
    required Rect? pageInk,
    required double width,
    required double height,
  }) {
    if (_aspectDiffers(width, height)) return true;
    final crop = pageNumber.isOdd ? odd : even;
    if (crop == null || pageInk == null) return false;
    const overflow = BookReaderConfig.pdfTrimOutlierOverflow;
    if (pageInk.left < crop.left - overflow ||
        pageInk.top < crop.top - overflow ||
        pageInk.right > crop.right + overflow ||
        pageInk.bottom > crop.bottom + overflow) {
      return true;
    }
    final cropArea = crop.width * crop.height;
    final inkArea = pageInk.width * pageInk.height;
    if (cropArea > 0 &&
        inkArea < cropArea * BookReaderConfig.pdfTrimOutlierMinAreaRatio) {
      return true;
    }
    return false;
  }

  bool _aspectDiffers(double width, double height) {
    final base = medianAspect;
    if (base == null || base <= 0 || width <= 0 || height <= 0) return false;
    final aspect = width / height;
    return (aspect - base).abs() / base >
        BookReaderConfig.pdfTrimOutlierAspectRatio;
  }

  /// A copy with [pageNumber] marked as an outlier shown whole.
  PdfMarginBounds withOutlier(int pageNumber) {
    if (outliers.contains(pageNumber)) return this;
    return PdfMarginBounds(
      odd: odd,
      even: even,
      medianAspect: medianAspect,
      outliers: Set.unmodifiable({...outliers, pageNumber}),
    );
  }

  /// These bounds as JSON, for [PdfMarginBounds.fromJson].
  Map<String, Object?> toJson() {
    List<double>? encodeRect(Rect? r) => r == null
        ? null
        : [_round(r.left), _round(r.top), _round(r.right), _round(r.bottom)];
    final sortedOutliers = outliers.toList()..sort();
    return {
      if (odd != null) 'odd': encodeRect(odd),
      if (even != null) 'even': encodeRect(even),
      if (medianAspect != null) 'aspect': _round(medianAspect!),
      if (sortedOutliers.isNotEmpty) 'outliers': sortedOutliers,
    };
  }

  static double _round(double value) => (value * 10000).round() / 10000;

  @override
  bool operator ==(Object other) =>
      other is PdfMarginBounds &&
      other.odd == odd &&
      other.even == even &&
      other.medianAspect == medianAspect &&
      setEquals(other.outliers, outliers);

  @override
  int get hashCode =>
      Object.hash(odd, even, medianAspect, Object.hashAllUnordered(outliers));
}

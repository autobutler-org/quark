import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/pdf_margin_bounds.dart';
import 'package:quark/utils/pdf_margin_finder.dart';

/// Builds a synthetic BGRA8888 page filled with [paper] RGB and paints dark
/// [ink] rectangles onto it.
Uint8List _pageImage({
  int width = 160,
  int height = 200,
  (int, int, int) paper = (255, 255, 255),
  List<({int x0, int y0, int x1, int y1, (int, int, int) color})> rects =
      const [],
}) {
  final pixels = Uint8List(width * height * 4);
  void setPixel(int x, int y, (int, int, int) rgb) {
    if (x < 0 || y < 0 || x >= width || y >= height) return;
    final off = (y * width + x) * 4;
    pixels[off] = rgb.$3; // B
    pixels[off + 1] = rgb.$2; // G
    pixels[off + 2] = rgb.$1; // R
    pixels[off + 3] = 255; // A
  }

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      setPixel(x, y, paper);
    }
  }
  for (final r in rects) {
    for (var y = r.y0; y < r.y1; y++) {
      for (var x = r.x0; x < r.x1; x++) {
        setPixel(x, y, r.color);
      }
    }
  }
  return pixels;
}

void main() {
  const black = (20, 20, 20);

  group('PdfMarginFinder.findPageInkBounds', () {
    test('finds even margins on a synthetic page', () {
      // 20% left/right, 15% top/bottom margins on 160x200.
      final pixels = _pageImage(
        rects: [(x0: 32, y0: 30, x1: 128, y1: 170, color: black)],
      );
      final bounds = PdfMarginFinder.findPageInkBounds(
        pixels,
        width: 160,
        height: 200,
      );
      expect(bounds, isNotNull);
      expect(bounds!.left, closeTo(0.20, 0.001));
      expect(bounds.top, closeTo(0.15, 0.001));
      expect(bounds.right, closeTo(0.80, 0.001));
      expect(bounds.bottom, closeTo(0.85, 0.001));
    });

    test('finds uneven margins on a synthetic page', () {
      // Wide left gutter (30%), narrow right margin (10%), uneven top/bottom.
      final pixels = _pageImage(
        rects: [(x0: 48, y0: 20, x1: 144, y1: 160, color: black)],
      );
      final bounds = PdfMarginFinder.findPageInkBounds(
        pixels,
        width: 160,
        height: 200,
      );
      expect(bounds, isNotNull);
      expect(bounds!.left, closeTo(0.30, 0.001));
      expect(bounds.top, closeTo(0.10, 0.001));
      expect(bounds.right, closeTo(0.90, 0.001));
      expect(bounds.bottom, closeTo(0.80, 0.001));
    });

    test('ignores stray specks in the margins while keeping body text', () {
      // Main text block at [32..128, 30..170] plus specks in corners & side.
      final pixels = _pageImage(
        rects: [
          (x0: 32, y0: 30, x1: 128, y1: 170, color: black),
          // 3x3 dust speck in top-left corner.
          (x0: 4, y0: 4, x1: 7, y1: 7, color: black),
          // 2x2 speck beside the text block on the right margin.
          (x0: 152, y0: 100, x1: 154, y1: 102, color: black),
          // 3x2 speck near the bottom margin.
          (x0: 80, y0: 192, x1: 83, y1: 194, color: black),
        ],
      );
      final bounds = PdfMarginFinder.findPageInkBounds(
        pixels,
        width: 160,
        height: 200,
      );
      expect(bounds, isNotNull);
      expect(bounds!.left, closeTo(0.20, 0.001));
      expect(bounds.top, closeTo(0.15, 0.001));
      expect(bounds.right, closeTo(0.80, 0.001));
      expect(bounds.bottom, closeTo(0.85, 0.001));
    });

    test('returns null for a blank white page', () {
      final pixels = _pageImage();
      expect(
        PdfMarginFinder.findPageInkBounds(pixels, width: 160, height: 200),
        isNull,
      );
    });

    test('returns null for a blank page with only a stray speck', () {
      final pixels = _pageImage(
        rects: [(x0: 12, y0: 12, x1: 15, y1: 15, color: black)],
      );
      expect(
        PdfMarginFinder.findPageInkBounds(pixels, width: 160, height: 200),
        isNull,
      );
    });

    test('handles cream scanned paper without mistaking paper for ink', () {
      final pixels = _pageImage(
        paper: (238, 232, 218),
        rects: [(x0: 32, y0: 40, x1: 128, y1: 160, color: (50, 45, 40))],
      );
      final bounds = PdfMarginFinder.findPageInkBounds(
        pixels,
        width: 160,
        height: 200,
      );
      expect(bounds, isNotNull);
      expect(bounds!.left, closeTo(0.20, 0.001));
      expect(bounds.top, closeTo(0.20, 0.001));
      expect(bounds.right, closeTo(0.80, 0.001));
      expect(bounds.bottom, closeTo(0.80, 0.001));
    });

    test('treats a full-bleed dark page as full ink', () {
      final pixels = _pageImage(paper: (30, 35, 40));
      final bounds = PdfMarginFinder.findPageInkBounds(
        pixels,
        width: 160,
        height: 200,
      );
      expect(bounds, const Rect.fromLTRB(0, 0, 1, 1));
    });
  });

  group('PdfMarginFinder.samplePageNumbers', () {
    test('samples every page of a short PDF', () {
      expect(PdfMarginFinder.samplePageNumbers(5), [1, 2, 3, 4, 5]);
    });

    test('samples balanced odd and even interior pages on a long PDF', () {
      final pages = PdfMarginFinder.samplePageNumbers(120, maxSamples: 12);
      expect(pages, hasLength(12));
      expect(pages.contains(1), isFalse);
      expect(pages.contains(120), isFalse);
      expect(pages.where((p) => p.isOdd), hasLength(6));
      expect(pages.where((p) => p.isEven), hasLength(6));
    });
  });

  group('PdfMarginFinder.robustMarginBound', () {
    test('ignores one outlier page with a stray mark at the edge', () {
      final bound = PdfMarginFinder.robustMarginBound(const [
        Rect.fromLTRB(0.01, 0.02, 0.99, 0.98), // outlier / full figure
        Rect.fromLTRB(0.18, 0.14, 0.82, 0.86),
        Rect.fromLTRB(0.19, 0.15, 0.81, 0.85),
        Rect.fromLTRB(0.18, 0.15, 0.82, 0.85),
        Rect.fromLTRB(0.20, 0.14, 0.80, 0.86),
        Rect.fromLTRB(0.19, 0.15, 0.82, 0.85),
      ]);
      expect(bound, isNotNull);
      // 0.18 - 0.02 padding = 0.16; 0.82 + 0.02 = 0.84.
      expect(bound!.left, closeTo(0.16, 0.001));
      expect(bound.right, closeTo(0.84, 0.001));
      expect(bound.top, closeTo(0.12, 0.001));
      expect(bound.bottom, closeTo(0.88, 0.001));
    });

    test('returns null when margins are already negligible', () {
      final bound = PdfMarginFinder.robustMarginBound(const [
        Rect.fromLTRB(0.02, 0.02, 0.98, 0.98),
        Rect.fromLTRB(0.01, 0.02, 0.99, 0.98),
      ]);
      expect(bound, isNull);
    });
  });

  group('PdfMarginFinder.computeBookMarginBounds', () {
    const portrait = Size(612, 792);
    const landscape = Size(792, 612);

    test('measures odd and even pages separately and spots outlier pages', () {
      final ink = <int, Rect?>{
        // Page 1: cover / full-page title checked separately.
        1: const Rect.fromLTRB(0.02, 0.02, 0.98, 0.98),
        // Odd (right-hand) pages: wider left gutter (0.24..0.88).
        3: const Rect.fromLTRB(0.24, 0.14, 0.88, 0.86),
        5: const Rect.fromLTRB(0.24, 0.14, 0.88, 0.86),
        7: const Rect.fromLTRB(0.24, 0.14, 0.88, 0.86),
        9: const Rect.fromLTRB(0.24, 0.14, 0.88, 0.86),
        11: const Rect.fromLTRB(0.24, 0.14, 0.88, 0.86),
        // Page 13: full-page figure on an odd page.
        13: const Rect.fromLTRB(0.02, 0.03, 0.98, 0.97),
        // Even (left-hand) pages: wider right gutter (0.12..0.76).
        2: const Rect.fromLTRB(0.12, 0.14, 0.76, 0.86),
        4: const Rect.fromLTRB(0.12, 0.14, 0.76, 0.86),
        6: const Rect.fromLTRB(0.12, 0.14, 0.76, 0.86),
        8: const Rect.fromLTRB(0.12, 0.14, 0.76, 0.86),
        10: const Rect.fromLTRB(0.12, 0.14, 0.76, 0.86),
        // Page 12: sparse title/dedication page.
        12: const Rect.fromLTRB(0.35, 0.42, 0.65, 0.52),
        // Page 14: blank page.
        14: null,
        // Page 15: landscape foldout.
        15: const Rect.fromLTRB(0.10, 0.10, 0.90, 0.90),
      };
      final sizes = {
        for (final p in ink.keys) p: p == 15 ? landscape : portrait,
      };

      final bounds = PdfMarginFinder.computeBookMarginBounds(
        pageInkBounds: ink,
        pageSizes: sizes,
        excludedFromSample: const {1},
      );

      expect(bounds.hasTrim, isTrue);
      // Odd pages shifted right (larger left margin), even shifted left.
      expect(bounds.odd!.left, greaterThan(bounds.even!.left));
      expect(bounds.odd!.right, greaterThan(bounds.even!.right));
      // Cover (1), full-page figure (13), sparse title (12), and landscape
      // foldout (15) are all shown whole.
      expect(bounds.outliers, containsAll([1, 12, 13, 15]));
      expect(
        bounds.cropForPage(1, width: 612, height: 792),
        PdfMarginBounds.fullPage,
      );
      expect(
        bounds.cropForPage(13, width: 612, height: 792),
        PdfMarginBounds.fullPage,
      );
      expect(
        bounds.cropForPage(15, width: 792, height: 612),
        PdfMarginBounds.fullPage,
      );
      // Normal odd and even pages get their own parity's crop.
      expect(bounds.cropForPage(5, width: 612, height: 792), bounds.odd);
      expect(bounds.cropForPage(4, width: 612, height: 792), bounds.even);
    });
  });

  group('PdfMarginBounds JSON', () {
    test('round-trips bounds and outliers', () {
      const bounds = PdfMarginBounds(
        odd: Rect.fromLTRB(0.18, 0.12, 0.88, 0.88),
        even: Rect.fromLTRB(0.12, 0.12, 0.82, 0.88),
        medianAspect: 0.7727,
        outliers: {1, 14},
      );
      expect(PdfMarginBounds.fromJson(bounds.toJson()), bounds);
    });

    test('ignores malformed rect entries cleanly', () {
      final parsed = PdfMarginBounds.fromJson({
        'odd': [0.8, 0.1, 0.2, 0.9], // right < left -> invalid
        'even': 'not a list',
        'aspect': -1,
        'outliers': [0, -2, 'bad', 5],
      });
      expect(parsed, isNotNull);
      expect(parsed!.odd, isNull);
      expect(parsed.even, isNull);
      expect(parsed.medianAspect, isNull);
      expect(parsed.outliers, {5});
    });
  });
}

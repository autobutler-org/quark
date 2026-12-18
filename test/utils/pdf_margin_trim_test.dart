import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Orientation;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show PdfPageColor, PdfViewMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// Builds a synthetic white page of [width] x [height] pixels in [format].
Uint8List blankPage(
  int width,
  int height, {
  int r = 255,
  int g = 255,
  int b = 255,
  int a = 255,
  PdfPixelFormat format = PdfPixelFormat.rgba,
}) {
  final pixels = Uint8List(width * height * 4);
  final rOff = format == PdfPixelFormat.rgba ? 0 : 2;
  final bOff = format == PdfPixelFormat.rgba ? 2 : 0;
  for (var i = 0; i < pixels.length; i += 4) {
    pixels[i + rOff] = r;
    pixels[i + 1] = g;
    pixels[i + bOff] = b;
    pixels[i + 3] = a;
  }
  return pixels;
}

/// Paints a dark rectangle `[left, right) x [top, bottom)` onto [pixels].
void paintRect(
  Uint8List pixels, {
  required int width,
  required int height,
  required int left,
  required int top,
  required int right,
  required int bottom,
  int r = 20,
  int g = 20,
  int b = 20,
  int a = 255,
  PdfPixelFormat format = PdfPixelFormat.rgba,
}) {
  final rOff = format == PdfPixelFormat.rgba ? 0 : 2;
  final bOff = format == PdfPixelFormat.rgba ? 2 : 0;
  for (var y = top; y < bottom; y++) {
    if (y < 0 || y >= height) continue;
    for (var x = left; x < right; x++) {
      if (x < 0 || x >= width) continue;
      final offset = (y * width + x) * 4;
      pixels[offset + rOff] = r;
      pixels[offset + 1] = g;
      pixels[offset + bOff] = b;
      pixels[offset + 3] = a;
    }
  }
}

/// Paints horizontal text-like lines inside `[left, right) x [top, bottom)`.
void paintTextLines(
  Uint8List pixels, {
  required int width,
  required int height,
  required int left,
  required int top,
  required int right,
  required int bottom,
}) {
  for (var y = top; y < bottom; y += 4) {
    paintRect(
      pixels,
      width: width,
      height: height,
      left: left,
      top: y,
      right: right,
      bottom: (y + 2).clamp(0, bottom),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(mockSecureStorage);

  group('findInkBounds', () {
    test('finds even margins around a centered text block', () {
      final pixels = blankPage(100, 140);
      paintTextLines(
        pixels,
        width: 100,
        height: 140,
        left: 20,
        top: 21,
        right: 80,
        bottom: 119,
      );

      final bounds = findInkBounds(pixels, width: 100, height: 140);
      expect(bounds, isNotNull);
      expect(bounds!.left, closeTo(0.20, 0.01));
      expect(bounds.right, closeTo(0.80, 0.01));
      expect(bounds.top, closeTo(0.15, 0.01));
      expect(bounds.bottom, closeTo(0.85, 0.02));
    });

    test('finds uneven margins independently on all four sides', () {
      final pixels = blankPage(100, 100);
      paintTextLines(
        pixels,
        width: 100,
        height: 100,
        left: 10,
        top: 5,
        right: 70,
        bottom: 90,
      );

      final bounds = findInkBounds(pixels, width: 100, height: 100);
      expect(bounds, isNotNull);
      expect(bounds!.left, closeTo(0.10, 0.01));
      expect(bounds.top, closeTo(0.05, 0.01));
      expect(bounds.right, closeTo(0.70, 0.01));
      expect(bounds.bottom, closeTo(0.90, 0.02));
    });

    test('ignores a stray speck in the white margin', () {
      final pixels = blankPage(100, 140);
      paintTextLines(
        pixels,
        width: 100,
        height: 140,
        left: 20,
        top: 20,
        right: 80,
        bottom: 120,
      );
      // 2x2 stray dust speck near top-left and bottom-right paper edges.
      paintRect(
        pixels,
        width: 100,
        height: 140,
        left: 2,
        top: 3,
        right: 4,
        bottom: 5,
      );
      paintRect(
        pixels,
        width: 100,
        height: 140,
        left: 96,
        top: 135,
        right: 98,
        bottom: 137,
      );

      final bounds = findInkBounds(pixels, width: 100, height: 140);
      expect(bounds, isNotNull);
      expect(bounds!.left, closeTo(0.20, 0.01));
      expect(bounds.top, closeTo(0.14, 0.01));
      expect(bounds.right, closeTo(0.80, 0.01));
      expect(bounds.bottom, closeTo(0.85, 0.02));
    });

    test('returns null for a blank, transparent, or malformed page', () {
      expect(findInkBounds(blankPage(100, 140), width: 100, height: 140), null);
      expect(
        findInkBounds(
          blankPage(100, 140, r: 0, g: 0, b: 0, a: 0),
          width: 100,
          height: 140,
        ),
        isNull,
      );
      expect(findInkBounds(Uint8List(0), width: 0, height: 100), isNull);
      expect(findInkBounds(Uint8List(10), width: 100, height: 100), isNull);
    });

    test('supports BGRA pixel order from pdfrx', () {
      // Bright yellow (R=255, G=255, B=200) has high luma (~0.98 -> paper),
      // whereas pure dark blue (R=0, G=0, B=180) has low luma (~0.05 -> ink).
      final bgra = blankPage(
        100,
        100,
        r: 255,
        g: 255,
        b: 255,
        format: PdfPixelFormat.bgra,
      );
      paintRect(
        bgra,
        width: 100,
        height: 100,
        left: 25,
        top: 20,
        right: 75,
        bottom: 80,
        r: 0,
        g: 0,
        b: 180,
        format: PdfPixelFormat.bgra,
      );

      final bounds = findInkBounds(
        bgra,
        width: 100,
        height: 100,
        format: PdfPixelFormat.bgra,
      );
      expect(bounds, isNotNull);
      expect(bounds!.left, closeTo(0.25, 0.01));
      expect(bounds.right, closeTo(0.75, 0.01));
      expect(bounds.top, closeTo(0.20, 0.01));
      expect(bounds.bottom, closeTo(0.80, 0.01));
    });
  });

  group('aggregatePdfMarginTrim and outliers', () {
    test(
      'computes separate left-hand (even) and right-hand (odd) page bounds',
      () {
        // Bound book: right-hand (odd) pages have a wider left gutter margin,
        // left-hand (even) pages have a wider right gutter margin.
        final oddText = const PdfPageBounds(
          left: 0.22,
          top: 0.12,
          right: 0.88,
          bottom: 0.88,
        );
        final evenText = const PdfPageBounds(
          left: 0.12,
          top: 0.12,
          right: 0.78,
          bottom: 0.88,
        );
        final samples = <int, PdfPageBounds?>{
          1: oddText,
          2: evenText,
          3: oddText,
          4: evenText,
          5: oddText,
          6: evenText,
          7: oddText,
          8: evenText,
        };

        final trim = aggregatePdfMarginTrim(samples);
        expect(trim.hasAnyTrim, isTrue);
        final pad = BookReaderConfig.pdfMarginTrimPadding;
        expect(trim.odd!.left, closeTo(0.22 - pad, 0.001));
        expect(trim.odd!.right, closeTo(0.88 + pad, 0.001));
        expect(trim.even!.left, closeTo(0.12 - pad, 0.001));
        expect(trim.even!.right, closeTo(0.78 + pad, 0.001));
        expect(trim.trimForPage(3), trim.odd);
        expect(trim.trimForPage(4), trim.even);
      },
    );

    test(
      'ignores a full-page figure or title page and marks outliers to show whole',
      () {
        const body = PdfPageBounds(
          left: 0.18,
          top: 0.14,
          right: 0.82,
          bottom: 0.86,
        );
        const fullPageFigure = PdfPageBounds(
          left: 0.02,
          top: 0.02,
          right: 0.98,
          bottom: 0.98,
        );
        const titlePage = PdfPageBounds(
          left: 0.35,
          top: 0.38,
          right: 0.65,
          bottom: 0.52,
        );

        final samples = <int, PdfPageBounds?>{
          1: titlePage, // sparse title page (odd)
          2: body,
          3: body,
          4: fullPageFigure, // full-page figure (even)
          5: body,
          6: body,
          7: body,
          8: body,
          9: body,
          10: body,
        };

        final trim = aggregatePdfMarginTrim(samples);
        expect(trim.odd, isNotNull);
        expect(trim.even, isNotNull);
        // Robust bounds stay tight around body text, unaffected by outliers.
        expect(trim.even!.left, greaterThan(0.14));
        expect(trim.even!.right, lessThan(0.86));
        // Both outliers are recorded and shown whole.
        expect(trim.outlierPages, containsAll([1, 4]));
        expect(trim.trimForPage(1), isNull);
        expect(trim.trimForPage(4), isNull);
        expect(trim.trimForPage(3), trim.odd);
        expect(trim.trimForPage(6), trim.even);

        // An unsampled full-page figure checked on demand is also shown whole.
        expect(
          trim.trimForPage(12, measuredPageBounds: fullPageFigure),
          isNull,
        );
      },
    );

    test('selectPdfMarginSamplePages covers short and long books evenly', () {
      expect(selectPdfMarginSamplePages(0), isEmpty);
      expect(selectPdfMarginSamplePages(5), [1, 2, 3, 4, 5]);

      final longSample = selectPdfMarginSamplePages(200);
      expect(
        longSample.length,
        lessThanOrEqualTo(BookReaderConfig.pdfMarginSamplePages),
      );
      expect(longSample.where((p) => p.isEven), isNotEmpty);
      expect(longSample.where((p) => p.isOdd), isNotEmpty);
      expect(longSample.every((p) => p >= 1 && p <= 200), isTrue);
    });

    test('reads back what it writes to JSON', () {
      final trim = PdfMarginTrim(
        odd: const PdfPageBounds(
          left: 0.18,
          top: 0.12,
          right: 0.86,
          bottom: 0.88,
        ),
        even: const PdfPageBounds(
          left: 0.14,
          top: 0.12,
          right: 0.82,
          bottom: 0.88,
        ),
        outlierPages: const {1, 14},
      );
      expect(PdfMarginTrim.fromJson(trim.toJson()), trim);
      expect(PdfMarginTrim.fromJson('not a map'), isNull);
    });
  });

  group('per-book caching in AppSettings', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.instance.load();
    });

    test('stores and restores trim measurements separately per book', () async {
      final bookA = PdfMarginTrim(
        odd: const PdfPageBounds(left: 0.2, top: 0.1, right: 0.8, bottom: 0.9),
        outlierPages: const {1},
      );
      final bookB = PdfMarginTrim(
        even: const PdfPageBounds(
          left: 0.15,
          top: 0.15,
          right: 0.85,
          bottom: 0.85,
        ),
      );

      await AppSettings.instance.setPdfMarginTrim(
        'host\u0000\u0000a.pdf',
        bookA,
      );
      await AppSettings.instance.setPdfMarginTrim(
        'host\u0000\u0000b.pdf',
        bookB,
      );

      expect(
        AppSettings.instance.pdfMarginTrim('host\u0000\u0000a.pdf'),
        bookA,
      );
      expect(
        AppSettings.instance.pdfMarginTrim('host\u0000\u0000b.pdf'),
        bookB,
      );
      expect(
        AppSettings.instance.pdfMarginTrim('host\u0000\u0000missing.pdf'),
        isNull,
      );
    });

    test('evicts oldest entries past maxCachedPdfMarginTrims', () async {
      final sample = PdfMarginTrim(
        odd: const PdfPageBounds(left: 0.2, top: 0.1, right: 0.8, bottom: 0.9),
      );
      const cap = BookReaderConfig.maxCachedPdfMarginTrims;
      for (var i = 0; i <= cap; i++) {
        await AppSettings.instance.setPdfMarginTrim('book-$i', sample);
      }
      expect(AppSettings.instance.pdfMarginTrim('book-0'), isNull);
      expect(AppSettings.instance.pdfMarginTrim('book-1'), sample);
      expect(AppSettings.instance.pdfMarginTrim('book-$cap'), sample);
    });

    test('shares page color and trim margins across orientations while keeping '
        'layout mode per orientation', () async {
      await AppSettings.instance.setPdfViewSettings(
        Orientation.landscape,
        const PdfViewSettings(mode: PdfViewMode.twoPages),
      );
      await AppSettings.instance.setPdfViewSettings(
        Orientation.portrait,
        const PdfViewSettings(
          mode: PdfViewMode.onePage,
          pageColor: PdfPageColor.dark,
          trimMargins: true,
        ),
      );

      final landscape = AppSettings.instance.pdfViewSettings(
        Orientation.landscape,
      );
      expect(landscape.mode, PdfViewMode.twoPages);
      expect(landscape.pageColor, PdfPageColor.dark);
      expect(landscape.trimMargins, isTrue);

      final portrait = AppSettings.instance.pdfViewSettings(
        Orientation.portrait,
      );
      expect(portrait.mode, PdfViewMode.onePage);
      expect(portrait.pageColor, PdfPageColor.dark);
      expect(portrait.trimMargins, isTrue);
    });
  });
}

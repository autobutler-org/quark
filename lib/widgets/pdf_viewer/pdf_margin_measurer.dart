import 'dart:math' as math;

import 'package:pdfrx/pdfrx.dart' hide PdfPixelFormat;
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/pdf_margin_trim.dart';

/// Renders [page] at low resolution ([BookReaderConfig.pdfMarginRenderMaxDimension]
/// on its longest side) with [PdfPageRenderPriority.low] so it never blocks
/// visible page renders or page turns, and returns its normalized ink bounds
/// (#4904).
///
/// Always disposes the rendered [PdfImage]. Returns null if the page is blank
/// or cannot be rendered.
Future<PdfPageBounds?> measurePdfPageInkBounds(PdfPage page) async {
  if (page.width <= 0 || page.height <= 0) return null;
  final maxDim = BookReaderConfig.pdfMarginRenderMaxDimension;
  final scale = maxDim / math.max(page.width, page.height);
  final width = math.max(1, (page.width * scale).round());
  final height = math.max(1, (page.height * scale).round());
  final image = await page.render(
    width: width,
    height: height,
    fullWidth: width.toDouble(),
    fullHeight: height.toDouble(),
    backgroundColor: 0xffffffff,
    priority: PdfPageRenderPriority.low,
  );
  if (image == null) return null;
  try {
    return findInkBounds(
      image.pixels,
      width: image.width,
      height: image.height,
      format: PdfPixelFormat.bgra,
    );
  } finally {
    image.dispose();
  }
}

/// Samples up to [BookReaderConfig.pdfMarginSamplePages] pages across
/// [document] at low resolution and computes robust per-book [PdfMarginTrim]
/// bounds (#4904).
///
/// Checks [isCanceled] before each page so closing the viewer or turning trim
/// off aborts cleanly without wasted work.
Future<PdfMarginTrim?> measurePdfDocumentMargins(
  PdfDocument document, {
  bool Function()? isCanceled,
}) async {
  final pages = document.pages;
  if (pages.isEmpty) return PdfMarginTrim.none;
  final sampleNumbers = selectPdfMarginSamplePages(pages.length);
  final samples = <int, PdfPageBounds?>{};
  for (final number in sampleNumbers) {
    if (isCanceled?.call() == true) return null;
    if (number < 1 || number > pages.length) continue;
    try {
      samples[number] = await measurePdfPageInkBounds(pages[number - 1]);
    } catch (_) {
      // One unreadable sample page should not abort the rest of the sample.
    }
  }
  if (isCanceled?.call() == true) return null;
  return aggregatePdfMarginTrim(samples);
}

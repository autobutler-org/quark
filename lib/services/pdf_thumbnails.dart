/// Renders the cover of a PDF (#4888), its first page, as a PNG with a long
/// edge of 400 that the Quark resizes into its thumbnail tiers. The Quark
/// renders no PDF itself, so the first client to ask renders the cover and
/// uploads it.
///
/// The PDF is read with range requests, as the viewer reads it, so a large
/// one costs the bytes its first page needs rather than the whole file.
/// Every function here returns null rather than throwing when it cannot
/// render: a book with no cover gets one the client draws.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/client_thumbnail_config.dart';

/// The first page of the PDF at [path] on [serial], or null when it has no
/// page or will not open.
Future<Uint8List?> renderPdfFileThumbnail(String path, {String? serial}) async {
  PdfDocument? document;
  try {
    await pdfrxFlutterInitialize();
    document = await PdfDocument.openUri(
      FilesService.downloadUrl(path, serial: serial),
      headers: FilesService.instance.authHeaders,
      preferRangeAccess: true,
      // A cover is never worth a password prompt.
      passwordProvider: () => null,
    );
    if (document.pages.isEmpty) return null;
    final page = document.pages.first;
    final scale =
        ClientThumbnailConfig.longEdge / math.max(page.width, page.height);
    final image = await page.renderForDisplay(
      fullWidth: page.width * scale,
      fullHeight: page.height * scale,
      pixelSizeThreshold: ClientThumbnailConfig.longEdge,
    );
    if (image == null) return null;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  } catch (e) {
    debugPrint('[pdf_thumbnails.dart] No cover for $path: $e');
    return null;
  } finally {
    await document?.dispose();
  }
}

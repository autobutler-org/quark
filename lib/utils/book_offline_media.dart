import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/utils/book_offline_media_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/book_offline_media_web.dart'
    as platform;

/// Platform-conditional helpers for rendering locally stored offline book
/// images and PDFs without importing `dart:io` into shared or web code (#4920).

/// Returns an [ImageProvider] reading the local file at [filePath], or null on
/// web or when the file does not exist.
ImageProvider? bookOfflineFileImage(String? filePath) =>
    platform.bookOfflineFileImagePlatform(filePath);

/// Builds a local [PdfViewer] reading [filePath] from disk, or null on web or
/// when the file does not exist.
Widget? bookOfflinePdfViewer({
  required String filePath,
  required PdfViewerController controller,
  required PdfViewerParams params,
}) => platform.bookOfflinePdfViewerPlatform(
  filePath: filePath,
  controller: controller,
  params: params,
);

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Native (`dart:io`) offline book media loaders (#4920).

/// Returns a [FileImage] for [filePath] when the file exists on disk.
ImageProvider? bookOfflineFileImagePlatform(String? filePath) {
  if (filePath == null || filePath.isEmpty) return null;
  final file = File(filePath);
  if (!file.existsSync()) return null;
  return FileImage(file);
}

/// Builds `PdfViewer.file` for [filePath] when the file exists on disk.
Widget? bookOfflinePdfViewerPlatform({
  required String filePath,
  required PdfViewerController controller,
  required PdfViewerParams params,
}) {
  if (filePath.isEmpty) return null;
  final file = File(filePath);
  if (!file.existsSync()) return null;
  return PdfViewer.file(filePath, controller: controller, params: params);
}

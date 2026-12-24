import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Web no-op stubs for offline book media loaders (#4920).

/// Always returns null on web.
ImageProvider? bookOfflineFileImagePlatform(String? filePath) => null;

/// Always returns null on web.
Widget? bookOfflinePdfViewerPlatform({
  required String filePath,
  required PdfViewerController controller,
  required PdfViewerParams params,
}) => null;

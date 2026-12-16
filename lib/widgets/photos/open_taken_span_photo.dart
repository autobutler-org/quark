import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/overlay_history.dart';

/// Opens the item at [index] of [span] (#4830): a video in the player, a
/// photo in the viewer, which steps through the rest of the span. A failure
/// to load the photo is said in a snack bar.
Future<void> openTakenSpanPhoto(
  BuildContext context,
  TakenSpanController span,
  int index,
) async {
  final video = span.videoAt(index);
  if (video != null) {
    return ImageViewerPage.pushVideoPlayer(context, video.url, video.name);
  }
  try {
    final (bytes, name, relPath, serial) = await span.loadPhotoAt(index);
    if (!context.mounted) return;
    await pushWithBrowserBack<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ImageViewerPage(
          bytes: bytes,
          name: name,
          relPath: relPath,
          serial: serial,
          initialIndex: index,
          imageCount: span.photos.length,
          totalCount: span.total,
          onLoadMore: span.loadMore,
          getImageCount: () async => span.photos.length,
          onLoadImage: span.loadPhotoAt,
          videoAt: span.videoAt,
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      showMessage(context, Errors.message(e, 'open the photo'));
    }
  }
}

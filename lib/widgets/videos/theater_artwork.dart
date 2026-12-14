import 'package:material_ui/material_ui.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/thumbnail_backfill.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/widgets/thumbnails/backfilling_thumbnail.dart';

/// The picture on a theater tile or episode row (#4709): the local poster
/// when the folder holds one, otherwise a frame of the video itself.
///
/// The poster is an image the Quark thumbnails as it does any photo. The
/// frame is the video's thumbnail, which this device renders and uploads
/// through [ThumbnailBackfill] when the Quark has none, since the Quark never
/// decodes video itself. While either loads, or when neither can be had, it
/// draws nothing, leaving the package tile's film glyph showing.
class TheaterArtwork extends StatelessWidget {
  /// Creates the picture for the video at [videoPath] on [serial], or the
  /// poster at [posterPath] when it is not empty.
  const TheaterArtwork({
    required this.videoPath,
    this.posterPath = '',
    this.serial = '',
    this.backfill,
    super.key,
  });

  /// The video's files-relative path.
  final String videoPath;

  /// The poster's files-relative path; empty when there is none.
  final String posterPath;

  /// The drive both are on; empty for the internal one.
  final String serial;

  /// The backfill a missing frame asks; [ThumbnailBackfill.instance] when
  /// null.
  final ThumbnailBackfill? backfill;

  @override
  Widget build(BuildContext context) {
    final drive = serial.isEmpty ? null : serial;
    Widget image(String path, {Key? key, ImageErrorWidgetBuilder? onError}) =>
        Image(
          key: key,
          image: ThumbnailCacheManager.image(
            FilesService.constructThumbnailUrl(path, serial: drive),
          ),
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          errorBuilder:
              onError ?? (context, error, stack) => const SizedBox.shrink(),
        );
    if (posterPath.isNotEmpty) return image(posterPath);
    return BackfillingThumbnail(
      path: videoPath,
      serial: drive,
      backfill: backfill,
      builder: (context, generation, onFailed) => image(
        videoPath,
        key: ValueKey('theater_artwork_${serial}_${videoPath}_$generation'),
        onError: (context, error, stack) {
          onFailed(error);
          return const SizedBox.shrink();
        },
      ),
    );
  }
}

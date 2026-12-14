import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/theater_controller.dart';
import 'package:quark/models/theater.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/videos/theater_artwork.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything under a show's app bar (#4709): its seasons and episodes as a
/// [TheaterSeasonList], each episode with a frame of itself.
///
/// [show] is null when the theater has no show at that folder: still
/// loading, failed to load, or gone since the link was made.
///
/// Key prefixes: the package widget's `theater_season_<number>` and
/// `theater_episode_<id>`, where an id is the episode's path, prefixed by
/// `<serial>:` off the internal drive.
class VideosShowBody extends StatelessWidget {
  /// Shows [show] from [controller]'s theater.
  const VideosShowBody({
    required this.controller,
    required this.show,
    required this.loading,
    required this.onOpenVideo,
    super.key,
  });

  /// The theater's state, for its error.
  final TheaterController controller;

  /// The show to list; null when there is none.
  final TheaterShow? show;

  /// Whether the first listing is on its way, with nothing to show.
  final bool loading;

  /// Called with the drive and path of the episode to play.
  final void Function(String relPath, String serial) onOpenVideo;

  @override
  Widget build(BuildContext context) {
    final show = this.show;
    final episodes = {
      for (final e in show?.episodes ?? <TheaterEpisode>[]) e.video.id: e,
    };
    return TheaterSeasonList(
      seasons: show == null ? const [] : TheaterController.seasonItems(show),
      isLoading: loading,
      error: show == null && controller.error != null
          ? Errors.message(controller.error, 'load the show')
          : null,
      thumbnailBuilder: (context, item) {
        final video = episodes[item.id]!.video;
        return TheaterArtwork(
          videoPath: video.relPath,
          serial: video.deviceSerial,
        );
      },
      onOpen: (item) {
        final video = episodes[item.id]!.video;
        onOpenVideo(video.relPath, video.deviceSerial);
      },
    );
  }
}

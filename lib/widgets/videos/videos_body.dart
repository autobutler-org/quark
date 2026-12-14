import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/theater_controller.dart';
import 'package:quark/models/in_progress_video.dart';
import 'package:quark/models/theater.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/videos/theater_artwork.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything under the Videos app bar (#4709): Movies and TV tabs, each a
/// [TheaterGrid] of posters under the Continue watching row.
///
/// It reads [controller] and changes nothing: every action calls back. An
/// error shows only while there is no theater to show; a failed refresh
/// keeps the last one on screen.
///
/// Key prefixes: the package widgets' `theater_grid`, `theater_tile_<id>`
/// (a film's id is its path, a show's its folder, each prefixed by
/// `<serial>:` off the internal drive), `continue_watching_row` and
/// `continue_watching_<id>`.
class VideosBody extends StatelessWidget {
  /// Shows [controller]'s theater on [tab].
  const VideosBody({
    required this.controller,
    required this.loading,
    required this.tab,
    required this.onTabSelected,
    required this.onOpenVideo,
    required this.onOpenShow,
    super.key,
  });

  /// The theater's state.
  final TheaterController controller;

  /// Whether the first listing is on its way, with nothing to show.
  final bool loading;

  /// The tab to show.
  final VideosTab tab;

  /// Called with the tab picked.
  final ValueChanged<VideosTab> onTabSelected;

  /// Called with the drive and path of a film or a Continue watching video
  /// to play.
  final void Function(String relPath, String serial) onOpenVideo;

  /// Called with the show tapped.
  final ValueChanged<TheaterShow> onOpenShow;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final error = c.theater == null && c.error != null
        ? Errors.message(c.error, 'load your videos')
        : null;
    final movies = {for (final m in c.movies) m.video.id: m};
    final shows = {for (final s in c.shows) TheaterController.showId(s): s};
    final inProgress = <String, InProgressVideo>{
      for (final (i, item) in c.continueItems.indexed) item.id: c.inProgress[i],
    };
    final header = ContinueWatchingRow(
      items: c.continueItems,
      onOpen: (item) {
        final video = inProgress[item.id]!;
        onOpenVideo(video.relPath, video.deviceSerial);
      },
    );
    return QuarkTabView(
      selectedIndex: tab.index,
      onTabSelected: (i) => onTabSelected(VideosTab.values[i]),
      tabs: [
        QuarkTab(
          label: 'Movies',
          child: TheaterGrid(
            items: c.movieItems,
            isLoading: loading,
            error: error,
            header: header,
            emptyHeadline: 'No films yet',
            emptySubtext:
                'Films you put in a folder named Movies show up here.',
            posterBuilder: (context, item) {
              final movie = movies[item.id]!;
              return TheaterArtwork(
                videoPath: movie.video.relPath,
                posterPath: movie.posterRelPath,
                serial: movie.video.deviceSerial,
              );
            },
            onOpen: (item) {
              final video = movies[item.id]!.video;
              onOpenVideo(video.relPath, video.deviceSerial);
            },
          ),
        ),
        QuarkTab(
          label: 'TV',
          child: TheaterGrid(
            items: c.showItems,
            isLoading: loading,
            error: error,
            header: header,
            emptyHeadline: 'No shows yet',
            emptySubtext:
                'Shows you put in a folder named TV or TV Shows show up '
                'here, one folder per show.',
            posterBuilder: (context, item) {
              final show = shows[item.id]!;
              final first = show.episodes.firstOrNull;
              return TheaterArtwork(
                videoPath: first?.video.relPath ?? '',
                posterPath: show.posterRelPath,
                serial: show.deviceSerial,
              );
            },
            onOpen: (item) => onOpenShow(shows[item.id]!),
          ),
        ),
      ],
    );
  }
}

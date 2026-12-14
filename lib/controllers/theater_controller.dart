import 'package:flutter/foundation.dart';
import 'package:quark/models/in_progress_video.dart';
import 'package:quark/models/theater.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Fetches the theater.
typedef LoadTheaterFn = Future<Theater> Function();

/// Fetches the user's started, unwatched videos.
typedef ListInProgressFn = Future<List<InProgressVideo>> Function({int limit});

/// State behind the Videos page and a show's page (#4709): the films and
/// shows in the Movies and TV folders, and the Continue watching row above
/// them.
///
/// A failed refresh keeps the theater it had and sets [error]; the next good
/// one clears it. The Continue watching row is never worth an error: when it
/// fails it is left empty.
class TheaterController extends ChangeNotifier with SafeNotifier {
  /// [loadTheater] and [listInProgress] default to the real service, so a
  /// test passes fakes.
  TheaterController({
    this.loadTheater = PlaybackPositionService.theater,
    this.listInProgress = PlaybackPositionService.listInProgress,
  });

  final LoadTheaterFn loadTheater;
  final ListInProgressFn listInProgress;

  Theater? _theater;
  List<InProgressVideo> _inProgress = const [];
  Object? _error;

  /// The last good theater; null before the first one arrives.
  Theater? get theater => _theater;

  /// The films, in title order.
  List<TheaterMovie> get movies => _theater?.movies ?? const [];

  /// The shows, in title order.
  List<TheaterShow> get shows => _theater?.shows ?? const [];

  /// The videos to offer in the Continue watching row.
  List<InProgressVideo> get inProgress => _inProgress;

  /// The thrown object from the last failed refresh; null after a good one.
  Object? get error => _error;

  /// The show whose folder is [relPath] on the drive [serial], or null when
  /// the theater holds no such show (yet).
  TheaterShow? showAt(String relPath, {String serial = ''}) {
    for (final show in shows) {
      if (show.relPath == relPath && show.deviceSerial == serial) return show;
    }
    return null;
  }

  /// Fetches the theater and the Continue watching row again.
  Future<void> refresh() async {
    final inProgress = listInProgress(
      limit: 20,
    ).then<List<InProgressVideo>?>((v) => v, onError: (_) => null);
    try {
      _theater = await loadTheater();
      _error = null;
    } catch (e) {
      _error = e;
    }
    _inProgress = await inProgress ?? const [];
    notifyListeners();
  }

  /// The films as `TheaterGrid` tiles, keyed by [TheaterVideo.id].
  List<TheaterTileItem> get movieItems => [
    for (final movie in movies)
      TheaterTileItem(
        id: movie.video.id,
        title: movie.title,
        subtitle: movie.year > 0 ? '${movie.year}' : '',
        watched: movie.video.state.watched,
        progress: _fraction(movie.video),
      ),
  ];

  /// The shows as `TheaterGrid` tiles, keyed by [showId]. A show is watched
  /// once every episode is, and its bar is how many episodes are watched,
  /// counting the started ones by how far in they are.
  List<TheaterTileItem> get showItems => [
    for (final show in shows) _showItem(show),
  ];

  /// The id a show's tile carries: its folder, prefixed by the drive when it
  /// is not the internal one.
  static String showId(TheaterShow show) => show.deviceSerial.isEmpty
      ? show.relPath
      : '${show.deviceSerial}:${show.relPath}';

  /// [show]'s seasons as `TheaterSeasonList` items, episodes keyed by
  /// [TheaterVideo.id].
  static List<TheaterSeasonItem> seasonItems(TheaterShow show) => [
    for (final season in show.seasons)
      TheaterSeasonItem(
        number: season.number,
        episodes: [
          for (final episode in season.episodes)
            TheaterEpisodeItem(
              id: episode.video.id,
              name: episode.video.name,
              number: episode.number,
              title: episode.title,
              watched: episode.video.state.watched,
              progress: _fraction(episode.video),
            ),
        ],
      ),
  ];

  /// The Continue watching row's cards, keyed as `ContinueWatchingSection`
  /// keys them.
  List<ContinueWatchingItem> get continueItems => [
    for (final video in _inProgress)
      ContinueWatchingItem(
        id: video.deviceSerial.isEmpty
            ? video.relPath
            : '${video.deviceSerial}:${video.relPath}',
        title: video.name,
        subtitle: video.folder,
        position: video.state.position,
        duration: video.state.duration,
      ),
  ];

  static TheaterTileItem _showItem(TheaterShow show) {
    final episodes = show.episodes.toList();
    final watched = episodes.where((e) => e.video.state.watched).length;
    final seen = episodes.fold<double>(
      0,
      (sum, e) => sum + (e.video.state.watched ? 1 : _fraction(e.video) ?? 0),
    );
    final seasons = show.seasons.length;
    return TheaterTileItem(
      id: showId(show),
      title: show.title,
      subtitle: seasons == 1 ? '1 season' : '$seasons seasons',
      watched: episodes.isNotEmpty && watched == episodes.length,
      progress: seen > 0 ? seen / episodes.length : null,
    );
  }

  /// How far into [video] the user is, from 0 to 1; null when they have not
  /// started it, have watched it, or its length is unknown.
  static double? _fraction(TheaterVideo video) {
    final state = video.state;
    if (state.watched ||
        state.position <= Duration.zero ||
        state.duration <= Duration.zero) {
      return null;
    }
    return (state.position.inMilliseconds / state.duration.inMilliseconds)
        .clamp(0.0, 1.0);
  }
}

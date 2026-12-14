import 'package:quark/models/playback_position.dart';

/// The signed-in user's theater (#4709), as `/api/v0/playback/theater`
/// describes it: the films in every folder named Movies and the shows in
/// every folder named TV, grouped by their file and folder names, each video
/// with the user's own playback state.
class Theater {
  const Theater({this.movies = const [], this.shows = const []});

  /// The films, in title order.
  final List<TheaterMovie> movies;

  /// The shows, in title order.
  final List<TheaterShow> shows;

  factory Theater.fromJson(Map<String, dynamic> json) => Theater(
    movies: _list(json['movies'], TheaterMovie.fromJson),
    shows: _list(json['shows'], TheaterShow.fromJson),
  );
}

List<T> _list<T>(Object? json, T Function(Map<String, dynamic>) parse) =>
    (json as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(parse)
        .toList(growable: false);

/// One video file in the theater and where the user is in it.
class TheaterVideo {
  const TheaterVideo({
    required this.relPath,
    required this.name,
    this.deviceSerial = '',
    this.state = const PlaybackPosition(),
  });

  /// The file's files-relative path.
  final String relPath;

  /// The file name, the last part of [relPath].
  final String name;

  /// The drive the file is on; empty for the internal one.
  final String deviceSerial;

  /// The user's playback state for the file.
  final PlaybackPosition state;

  /// A stable id for the file across drives: its path, prefixed by the drive
  /// when it is not the internal one.
  String get id => deviceSerial.isEmpty ? relPath : '$deviceSerial:$relPath';

  factory TheaterVideo.fromJson(Map<String, dynamic> json) => TheaterVideo(
    relPath: json['relPath'] as String? ?? '',
    name: json['name'] as String? ?? '',
    deviceSerial: json['deviceSerial'] as String? ?? '',
    state: PlaybackPosition.fromJson(
      json['state'] as Map<String, dynamic>? ?? const {},
    ),
  );
}

/// One film: its title and year read from its name, and a poster when its
/// folder holds one.
class TheaterMovie {
  const TheaterMovie({
    required this.video,
    required this.title,
    this.year = 0,
    this.posterRelPath = '',
  });

  /// The file the film plays.
  final TheaterVideo video;

  /// The film's title.
  final String title;

  /// The release year; 0 when the name gives none.
  final int year;

  /// A poster.jpg or folder.jpg beside the film, on its drive; empty when
  /// there is none.
  final String posterRelPath;

  factory TheaterMovie.fromJson(Map<String, dynamic> json) => TheaterMovie(
    video: TheaterVideo.fromJson(json),
    title: json['title'] as String? ?? '',
    year: (json['year'] as num?)?.toInt() ?? 0,
    posterRelPath: json['posterRelPath'] as String? ?? '',
  );
}

/// One show and its seasons.
class TheaterShow {
  const TheaterShow({
    required this.title,
    required this.relPath,
    this.deviceSerial = '',
    this.posterRelPath = '',
    this.seasons = const [],
  });

  /// The show's title.
  final String title;

  /// The show's folder, files-relative.
  final String relPath;

  /// The drive the show is on; empty for the internal one.
  final String deviceSerial;

  /// A poster.jpg or folder.jpg in the show's folder; empty when none.
  final String posterRelPath;

  /// The seasons, in order, Specials last.
  final List<TheaterSeason> seasons;

  /// Every episode, in season and episode order.
  Iterable<TheaterEpisode> get episodes => seasons.expand((s) => s.episodes);

  factory TheaterShow.fromJson(Map<String, dynamic> json) => TheaterShow(
    title: json['title'] as String? ?? '',
    relPath: json['relPath'] as String? ?? '',
    deviceSerial: json['deviceSerial'] as String? ?? '',
    posterRelPath: json['posterRelPath'] as String? ?? '',
    seasons: _list(json['seasons'], TheaterSeason.fromJson),
  );
}

/// One season of a show.
class TheaterSeason {
  const TheaterSeason({required this.number, this.episodes = const []});

  /// The season number; 0 is Specials.
  final int number;

  /// The episodes, in order.
  final List<TheaterEpisode> episodes;

  factory TheaterSeason.fromJson(Map<String, dynamic> json) => TheaterSeason(
    number: (json['number'] as num?)?.toInt() ?? 0,
    episodes: _list(json['episodes'], TheaterEpisode.fromJson),
  );
}

/// One episode of a season.
class TheaterEpisode {
  const TheaterEpisode({required this.video, this.number = 0, this.title = ''});

  /// The file the episode plays.
  final TheaterVideo video;

  /// The episode's number in its season; 0 when its name gives none.
  final int number;

  /// The episode's title; empty when its name gives none.
  final String title;

  factory TheaterEpisode.fromJson(Map<String, dynamic> json) => TheaterEpisode(
    video: TheaterVideo.fromJson(json),
    number: (json['number'] as num?)?.toInt() ?? 0,
    title: json['title'] as String? ?? '',
  );
}

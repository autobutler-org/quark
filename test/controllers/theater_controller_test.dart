import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/theater_controller.dart';
import 'package:quark/models/in_progress_video.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/theater.dart';

TheaterVideo _video(
  String path, {
  bool watched = false,
  int position = 0,
  int duration = 0,
  String serial = '',
}) => TheaterVideo(
  relPath: path,
  name: path.split('/').last,
  deviceSerial: serial,
  state: PlaybackPosition(
    watched: watched,
    position: Duration(minutes: position),
    duration: Duration(minutes: duration),
  ),
);

final _harbor = TheaterShow(
  title: 'Harbor',
  relPath: 'TV/Harbor',
  deviceSerial: 'USB1',
  seasons: [
    TheaterSeason(
      number: 1,
      episodes: [
        TheaterEpisode(
          video: _video('TV/Harbor/S1/e1.mkv', watched: true, serial: 'USB1'),
          number: 1,
          title: 'Pilot',
        ),
        TheaterEpisode(
          video: _video(
            'TV/Harbor/S1/e2.mkv',
            position: 10,
            duration: 40,
            serial: 'USB1',
          ),
          number: 2,
        ),
      ],
    ),
  ],
);

final _theater = Theater(
  movies: [
    TheaterMovie(
      video: _video('Movies/Arrival.mp4', position: 30, duration: 120),
      title: 'Arrival',
      year: 2016,
    ),
    TheaterMovie(
      video: _video('Movies/Heist.mkv', watched: true),
      title: 'Heist',
    ),
  ],
  shows: [_harbor],
);

/// The state behind the Videos pages (#4709).
void main() {
  test('maps films and shows to tiles with their watched state', () async {
    final controller = TheaterController(
      loadTheater: () async => _theater,
      listInProgress: ({int limit = 20}) async => const [],
    );
    addTearDown(controller.dispose);
    await controller.refresh();

    final [arrival, heist] = controller.movieItems;
    expect(arrival.id, 'Movies/Arrival.mp4');
    expect(arrival.subtitle, '2016');
    expect(arrival.progress, 0.25);
    expect(arrival.watched, isFalse);
    expect(heist.subtitle, '');
    expect(heist.watched, isTrue);
    expect(heist.progress, isNull);

    final harbor = controller.showItems.single;
    expect(harbor.id, 'USB1:TV/Harbor');
    expect(harbor.subtitle, '1 season');
    expect(harbor.watched, isFalse);
    // One episode watched and a quarter of the other: 1.25 of 2.
    expect(harbor.progress, 0.625);

    final season = TheaterController.seasonItems(_harbor).single;
    expect(season.title, 'Season 1');
    expect(season.watchedCount, 1);
    expect(season.episodes.map((e) => e.label), ['1. Pilot', 'Episode 2']);
    expect(season.episodes.last.progress, 0.25);

    expect(controller.showAt('TV/Harbor', serial: 'USB1'), same(_harbor));
    expect(controller.showAt('TV/Harbor'), isNull);
  });

  test('a failed refresh keeps the last theater and sets the error', () async {
    Object? failure;
    final controller = TheaterController(
      loadTheater: () async {
        if (failure != null) throw failure;
        return _theater;
      },
      listInProgress: ({int limit = 20}) async => const [
        InProgressVideo(relPath: 'Movies/Arrival.mp4', name: 'Arrival.mp4'),
      ],
    );
    addTearDown(controller.dispose);
    await controller.refresh();
    expect(controller.continueItems.single.id, 'Movies/Arrival.mp4');

    failure = Exception('offline');
    await controller.refresh();
    expect(controller.error, failure);
    expect(controller.movies, hasLength(2));

    failure = null;
    await controller.refresh();
    expect(controller.error, isNull);
  });

  test('a failed Continue watching list leaves the row empty', () async {
    final controller = TheaterController(
      loadTheater: () async => _theater,
      listInProgress: ({int limit = 20}) async => throw Exception('nope'),
    );
    addTearDown(controller.dispose);
    await controller.refresh();
    expect(controller.error, isNull);
    expect(controller.continueItems, isEmpty);
  });
}

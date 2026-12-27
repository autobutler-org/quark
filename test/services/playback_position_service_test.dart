import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The video resume API client (#2985): the routes it calls, what it sends,
/// and what it reads back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('get asks for one file on one device and reads its state', () async {
    answer(200, {
      'positionMs': 4000,
      'durationMs': 10000,
      'watched': false,
      'updatedAt': '2026-10-10T09:30:00Z',
    });

    final state = await PlaybackPositionService.get(
      'Movies/clip.mp4',
      serial: 'USB1',
    );

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/playback');
    expect(requests.single.url.queryParameters, {
      'relPath': 'Movies/clip.mp4',
      'deviceSerial': 'USB1',
    });
    expect(state.position, const Duration(seconds: 4));
    expect(state.duration, const Duration(seconds: 10));
    expect(state.watched, isFalse);
    expect(state.updatedAt, DateTime.utc(2026, 10, 10, 9, 30));
  });

  test('save puts the position and adopts the state as stored', () async {
    answer(200, {'positionMs': 0, 'durationMs': 10000, 'watched': true});

    final state = await PlaybackPositionService.save(
      'Movies/clip.mp4',
      position: const Duration(milliseconds: 9800),
      duration: const Duration(seconds: 10),
    );

    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/playback');
    expect(jsonDecode(requests.single.body), {
      'relPath': 'Movies/clip.mp4',
      'deviceSerial': '',
      'positionMs': 9800,
      'durationMs': 10000,
    });
    expect(state.watched, isTrue);
    expect(state.position, Duration.zero);
  });

  test('setWatched puts the flag to the watched route', () async {
    answer(200, {'positionMs': 0, 'durationMs': 0, 'watched': false});

    final state = await PlaybackPositionService.setWatched(
      'Movies/clip.mp4',
      serial: 'USB1',
      watched: false,
    );

    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/playback/watched');
    expect(jsonDecode(requests.single.body), {
      'relPath': 'Movies/clip.mp4',
      'deviceSerial': 'USB1',
      'watched': false,
    });
    expect(state.watched, isFalse);
    expect(state.position, Duration.zero);
    expect(state.duration, Duration.zero);
    expect(state.updatedAt, isNull);
  });

  test('listInProgress asks for a capped list and reads each video', () async {
    answer(200, [
      {
        'deviceSerial': 'USB1',
        'relPath': 'Shows/Harbor/S01E03.mkv',
        'name': 'S01E03.mkv',
        'positionMs': 60000,
        'durationMs': 120000,
        'updatedAt': '2026-12-01T12:00:00Z',
      },
      {
        'deviceSerial': '',
        'relPath': 'clip.mp4',
        'name': 'clip.mp4',
        'positionMs': 1000,
        'durationMs': 0,
        'updatedAt': '2026-12-01T11:00:00Z',
      },
    ]);

    final videos = await PlaybackPositionService.listInProgress(limit: 5);

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/playback/in-progress');
    expect(requests.single.url.queryParameters, {
      'limit': '5',
      'kind': 'video',
    });
    expect(videos.map((v) => v.relPath), [
      'Shows/Harbor/S01E03.mkv',
      'clip.mp4',
    ]);
    expect(videos.first.deviceSerial, 'USB1');
    expect(videos.first.folder, 'Shows/Harbor');
    expect(videos.first.state.position, const Duration(minutes: 1));
    expect(videos.first.state.duration, const Duration(minutes: 2));
    expect(videos.last.folder, '');
  });

  test(
    'listInProgressAudio asks for kind=audio and parses isFolder (#4932)',
    () async {
      answer(200, [
        {
          'deviceSerial': '',
          'relPath': 'Audiobooks/Dune',
          'name': 'Dune',
          'positionMs': 900000,
          'durationMs': 1800000,
          'isFolder': true,
        },
      ]);

      final items = await PlaybackPositionService.listInProgressAudio(
        limit: 10,
      );

      expect(requests.single.url.path, '$apiBasePath/playback/in-progress');
      expect(requests.single.url.queryParameters, {
        'limit': '10',
        'kind': 'audio',
      });
      expect(items.single.relPath, 'Audiobooks/Dune');
      expect(items.single.isFolder, isTrue);
    },
  );

  test('audiobook fetches and parses the manifest (#4932)', () async {
    answer(200, {
      'relPath': 'Audiobooks/Dune',
      'deviceSerial': 'USB1',
      'title': 'Dune',
      'authors': ['Frank Herbert'],
      'isFolder': true,
      'hasCover': true,
      'durationMs': 1200000,
      'tracks': [
        {
          'relPath': 'Audiobooks/Dune/01.mp3',
          'title': '01',
          'startMs': 0,
          'durationMs': 600000,
        },
      ],
      'chapters': [
        {
          'title': 'Chapter 1',
          'trackIndex': 0,
          'startMs': 0,
          'bookMs': 0,
          'durationMs': 600000,
        },
      ],
    });

    final manifest = await PlaybackPositionService.audiobook(
      'Audiobooks/Dune',
      serial: 'USB1',
    );

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/playback/audiobook');
    expect(requests.single.url.queryParameters, {
      'relPath': 'Audiobooks/Dune',
      'deviceSerial': 'USB1',
    });
    expect(manifest.title, 'Dune');
    expect(manifest.isFolder, isTrue);
    expect(manifest.tracks.single.relPath, 'Audiobooks/Dune/01.mp3');
    expect(manifest.chapters.single.title, 'Chapter 1');
  });

  group('theater (#4709)', () {
    test('reads films, shows, seasons and episodes with their state', () async {
      answer(200, {
        'libraries': [
          {'kind': 'movies', 'deviceSerial': '', 'relPath': 'Movies'},
        ],
        'movies': [
          {
            'deviceSerial': '',
            'relPath': 'Movies/Heist (2019)/heist.mkv',
            'name': 'heist.mkv',
            'state': {
              'positionMs': 60000,
              'durationMs': 120000,
              'watched': false,
            },
            'title': 'Heist',
            'year': 2019,
            'posterRelPath': 'Movies/Heist (2019)/poster.jpg',
          },
        ],
        'shows': [
          {
            'title': 'Harbor',
            'deviceSerial': 'USB1',
            'relPath': 'TV/Harbor',
            'seasons': [
              {
                'number': 1,
                'episodes': [
                  {
                    'deviceSerial': 'USB1',
                    'relPath': 'TV/Harbor/Season 1/Harbor S01E01.mkv',
                    'name': 'Harbor S01E01.mkv',
                    'state': {
                      'positionMs': 0,
                      'durationMs': 0,
                      'watched': true,
                    },
                    'number': 1,
                    'title': 'Pilot',
                  },
                ],
              },
            ],
          },
        ],
      });

      final theater = await PlaybackPositionService.theater();

      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '$apiBasePath/playback/theater');
      final heist = theater.movies.single;
      expect(heist.title, 'Heist');
      expect(heist.year, 2019);
      expect(heist.posterRelPath, 'Movies/Heist (2019)/poster.jpg');
      expect(heist.video.id, 'Movies/Heist (2019)/heist.mkv');
      expect(heist.video.state.position, const Duration(minutes: 1));

      final harbor = theater.shows.single;
      expect(harbor.posterRelPath, '');
      final pilot = harbor.episodes.single;
      expect(pilot.number, 1);
      expect(pilot.title, 'Pilot');
      expect(pilot.video.state.watched, isTrue);
      expect(pilot.video.id, 'USB1:TV/Harbor/Season 1/Harbor S01E01.mkv');
    });

    test('an empty answer is an empty theater', () async {
      answer(200, const <String, Object>{});

      final theater = await PlaybackPositionService.theater();

      expect(theater.movies, isEmpty);
      expect(theater.shows, isEmpty);
    });
  });

  for (final (name, call) in <(String, Future<Object?> Function())>[
    ('listInProgress', () => PlaybackPositionService.listInProgress()),
    ('audiobook', () => PlaybackPositionService.audiobook('Audiobooks/Dune')),
    ('get', () => PlaybackPositionService.get('a.mp4')),
    (
      'save',
      () => PlaybackPositionService.save(
        'a.mp4',
        position: Duration.zero,
        duration: Duration.zero,
      ),
    ),
    (
      'setWatched',
      () => PlaybackPositionService.setWatched('a.mp4', watched: true),
    ),
  ]) {
    test('$name throws the status of a refusal', () async {
      answer(404, {'error': 'no such file'});

      await expectLater(
        call(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
    });
  }
}

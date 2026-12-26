import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The music library API a slideshow picks its music from (#4179).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  // #4767: a track's lyrics, read from the Quark's own files.
  test('reads a track\'s lyrics and edit flags', () async {
    answer(200, {
      'lyrics': {
        'source': 'lrc',
        'synced': true,
        'lines': [
          {'timeMs': 1500, 'text': 'Hello'},
          {'timeMs': 3000, 'text': ''},
        ],
      },
      'editable': true,
      'canEmbed': true,
    });

    final lyrics = await MusicService.lyrics(
      relPath: 'Music/song.mp3',
      serial: 'STICK',
    );

    expect(requests.single.url.path, '$apiBasePath/music/lyrics');
    expect(requests.single.url.queryParameters, {
      'relPath': 'Music/song.mp3',
      'serial': 'STICK',
    });
    expect(lyrics.hasLyrics, isTrue);
    expect(lyrics.source, 'lrc');
    expect(lyrics.synced, isTrue);
    expect(lyrics.editable, isTrue);
    expect(lyrics.canEmbed, isTrue);
    expect(lyrics.lines, [
      (time: const Duration(milliseconds: 1500), text: 'Hello'),
      (time: const Duration(milliseconds: 3000), text: ''),
    ]);
  });

  test('a track without lyrics keeps edit flags with empty lines', () async {
    answer(200, {'lyrics': null, 'editable': true, 'canEmbed': false});

    final lyrics = await MusicService.lyrics(relPath: 'Music/song.wav');
    expect(lyrics.hasLyrics, isFalse);
    expect(lyrics.lines, isEmpty);
    expect(lyrics.source, isEmpty);
    expect(lyrics.synced, isFalse);
    expect(lyrics.editable, isTrue);
    expect(lyrics.canEmbed, isFalse);
    expect(requests.single.url.queryParameters, {'relPath': 'Music/song.wav'});
  });

  // #5445: lyrics a person typed or pasted, saved beside the track.
  test('saves a track\'s lyrics and reads back what the Quark kept', () async {
    answer(200, {
      'lyrics': {
        'source': 'lrc',
        'synced': false,
        'lines': [
          {'timeMs': 0, 'text': 'Hello'},
        ],
      },
      'editable': true,
      'canEmbed': true,
    });

    final lyrics = await MusicService.saveLyrics(
      relPath: 'Music/song.mp3',
      serial: 'STICK',
      text: 'Hello',
    );

    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/music/lyrics');
    expect(jsonDecode(requests.single.body), {
      'serial': 'STICK',
      'relPath': 'Music/song.mp3',
      'text': 'Hello',
    });
    expect(lyrics.source, 'lrc');
    expect(lyrics.editable, isTrue);
    expect(lyrics.lines, [(time: Duration.zero, text: 'Hello')]);

    answer(413, {'error': 'too long'});
    await expectLater(
      MusicService.saveLyrics(relPath: 'Music/song.mp3', text: 'Hello'),
      throwsA(
        isA<ApiException>().having((e) => e.statusCode, 'statusCode', 413),
      ),
    );
    expect(jsonDecode(requests.last.body)['serial'], '');
  });

  test('removes a track\'s lyrics file', () async {
    answer(204, null);

    await MusicService.deleteLyrics(relPath: 'Music/song.mp3');

    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '$apiBasePath/music/lyrics');
    expect(requests.single.url.queryParameters, {'relPath': 'Music/song.mp3'});

    answer(404, {'error': 'no lyrics file'});
    await expectLater(
      MusicService.deleteLyrics(relPath: 'Music/song.mp3', serial: 'STICK'),
      throwsA(
        isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404),
      ),
    );
    expect(requests.last.url.queryParameters['serial'], 'STICK');
  });

  // #4765: a track's ReplayGain values, read from its tags.
  test('reads a track\'s gain, null fields and all', () async {
    answer(200, {
      'gain': {
        'trackGainDb': -6.5,
        'trackPeak': null,
        'albumGainDb': -8,
        'albumPeak': 0.9,
      },
    });

    final gain = await MusicService.gain(
      relPath: 'Music/song.mp3',
      serial: 'STICK',
    );

    expect(requests.single.url.path, '$apiBasePath/music/gain');
    expect(requests.single.url.queryParameters, {
      'relPath': 'Music/song.mp3',
      'serial': 'STICK',
    });
    expect(gain!.trackGainDb, -6.5);
    expect(gain.trackPeak, isNull);
    expect(gain.albumGainDb, -8.0);
    expect(gain.albumPeak, 0.9);
  });

  test('an untagged track has no gain', () async {
    answer(200, {'gain': null});

    expect(await MusicService.gain(relPath: 'Music/song.mp3'), isNull);
  });

  test('lists the albums', () async {
    answer(200, {
      'albums': [
        {
          'albumKey': 'k1',
          'title': 'Blue',
          'albumArtist': 'Joni Mitchell',
          'trackCount': 10,
        },
      ],
      'total': 1,
    });

    final album = (await MusicService.listAlbums()).single;

    expect(requests.single.url.path, '$apiBasePath/music/albums');
    expect(requests.single.url.queryParameters['limit'], '200');
    expect(album.key, 'k1');
    expect(album.title, 'Blue');
    expect(album.albumArtist, 'Joni Mitchell');
    expect(album.trackCount, 10);
  });

  test("lists an album's tracks", () async {
    answer(200, {
      'tracks': [
        {
          'relPath': 'Music/Blue/01 All I Want.mp3',
          'serial': 'STICK',
          'title': 'All I Want',
        },
      ],
      'total': 1,
    });

    final track = (await MusicService.listAlbumTracks('k 1')).single;

    expect(requests.single.url.path, '$apiBasePath/music/tracks');
    expect(requests.single.url.queryParameters['albumKey'], 'k 1');
    expect(track.relPath, 'Music/Blue/01 All I Want.mp3');
    expect(track.serial, 'STICK');
    expect(track.title, 'All I Want');
  });

  test('reads every tag of a track, and filters by genre', () async {
    answer(200, {
      'tracks': [
        {
          'serial': '',
          'relPath': 'Music/Kind of Blue/01 So What.flac',
          'title': 'So What',
          'artist': 'Miles Davis',
          'albumArtist': 'Miles Davis',
          'album': 'Kind of Blue',
          'albumKey': 'kob',
          'genre': 'Jazz',
          'trackNo': 1,
          'discNo': 1,
          'year': 1959,
          'durationMs': 562000,
          'durationExact': true,
          'hasCover': true,
        },
      ],
      'total': 1,
    });

    final track = (await MusicService.listTracks(genre: 'Jazz')).single;

    final query = requests.single.url.queryParameters;
    expect(query['genre'], 'Jazz');
    expect(query.containsKey('albumKey'), isFalse);
    expect(track.artist, 'Miles Davis');
    expect(track.album, 'Kind of Blue');
    expect(track.albumKey, 'kob');
    expect(track.genre, 'Jazz');
    expect(track.durationMs, 562000);
    expect(track.hasCover, isTrue);
  });

  test('pages through a listing until its total', () async {
    answerWith((request) {
      final offset = int.parse(request.url.queryParameters['offset']!);
      return http.Response(
        jsonEncode({
          'artists': [
            if (offset < 2) {'name': 'A$offset'},
          ],
          'total': 2,
        }),
        200,
      );
    });

    final artists = await MusicService.listArtists();

    expect([for (final a in artists) a.name], ['A0', 'A1']);
    expect(requests, hasLength(2));
  });

  test('reads artists, genres and an album cover', () async {
    answerWith(
      (request) => http.Response(
        jsonEncode(switch (request.url.path) {
          '$apiBasePath/music/artists' => {
            'artists': [
              {
                'name': 'Nina Simone',
                'albumCount': 2,
                'trackCount': 20,
                'coverPath': 'Music/Nina/01.mp3',
                'coverSerial': 'STICK',
              },
            ],
            'total': 1,
          },
          '$apiBasePath/music/genres' => {
            'genres': [
              {'name': 'Soul', 'trackCount': 20},
            ],
          },
          _ => {
            'albums': [
              {
                'albumKey': 'k',
                'title': 'Pastel Blues',
                'year': 1965,
                'coverPath': 'Music/Nina/01.mp3',
                'coverSerial': 'STICK',
              },
            ],
            'total': 1,
          },
        }),
        200,
      ),
    );

    final artist = (await MusicService.listArtists()).single;
    final genre = (await MusicService.listGenres()).single;
    final album = (await MusicService.listAlbums(artist: 'Nina Simone')).single;

    expect(artist.albumCount, 2);
    expect(artist.trackCount, 20);
    expect(artist.coverSerial, 'STICK');
    expect(genre.name, 'Soul');
    expect(genre.trackCount, 20);
    expect(requests.last.url.queryParameters['artist'], 'Nina Simone');
    expect(album.year, 1965);
    expect(album.coverPath, 'Music/Nina/01.mp3');
  });

  test('searches and reads each hit', () async {
    answer(200, {
      'results': [
        {
          'track': {'relPath': 'a.mp3', 'title': 'Feeling Good'},
          'snippet': '<b>Feeling</b> Good',
        },
      ],
    });

    final hit = (await MusicService.search('feeling')).single;

    expect(requests.single.url.path, '$apiBasePath/music/search');
    expect(requests.single.url.queryParameters['q'], 'feeling');
    expect(hit.track.title, 'Feeling Good');
    expect(hit.snippet, '<b>Feeling</b> Good');
  });

  test('reads the status, scanning or not', () async {
    answer(200, {
      'trackCount': 0,
      'lastScanAt': '2026-01-02T03:04:05Z',
      'scanJobId': 7,
    });
    final scanning = await MusicService.status();
    expect(scanning.trackCount, 0);
    expect(scanning.scanJobId, 7);
    expect(scanning.isScanning, isTrue);
    expect(scanning.lastScanAt, DateTime.utc(2026, 1, 2, 3, 4, 5));

    answer(200, {'trackCount': 3, 'lastScanAt': null});
    final idle = await MusicService.status();
    expect(idle.isScanning, isFalse);
    expect(idle.lastScanAt, isNull);
  });

  test('queues a rescan', () async {
    answer(202, {'id': 9, 'kind': 'music_rescan'});
    await MusicService.rescan();
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/music/rescan');

    answer(403, {'error': 'admin only'});
    await expectLater(
      MusicService.rescan(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
  });

  test('a refusal throws the status for Errors to read', () async {
    answer(500, {'error': 'boom'});
    await expectLater(
      MusicService.listAlbums(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 500)),
    );
  });

  test('records a play and refuses non-2xx answers', () async {
    answer(204, '');
    await MusicService.recordPlay(
      serial: 'STICK',
      relPath: 'Music/Blue/01.mp3',
    );
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/music/plays');
    expect(jsonDecode(requests.single.body), {
      'serial': 'STICK',
      'relPath': 'Music/Blue/01.mp3',
    });

    answer(204, '');
    await MusicService.recordPlay(serial: null, relPath: 'Music/a.mp3');
    expect(jsonDecode(requests.last.body), {
      'serial': '',
      'relPath': 'Music/a.mp3',
    });

    answer(404, {'error': 'track not found'});
    await expectLater(
      MusicService.recordPlay(serial: null, relPath: 'missing.mp3'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
    );
  });

  test('lists play history sorted by recent or most played', () async {
    answer(200, {
      'tracks': [
        {
          'track': {
            'serial': 'STICK',
            'relPath': 'Music/Blue/01.mp3',
            'title': 'All I Want',
            'artist': 'Joni Mitchell',
            'hasCover': true,
          },
          'playCount': 5,
          'lastPlayedAt': '2026-05-01T10:00:00Z',
        },
      ],
    });

    final recent = await MusicService.listHistory();
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/music/history');
    expect(requests.single.url.queryParameters, {'sort': 'recent'});
    expect(recent.single.track.title, 'All I Want');
    expect(recent.single.track.hasCover, isTrue);
    expect(recent.single.playCount, 5);
    expect(recent.single.lastPlayedAt, DateTime.utc(2026, 5, 1, 10));

    answer(200, {'tracks': []});
    final most = await MusicService.listHistory(
      sort: MusicHistorySort.most,
      limit: 10,
    );
    expect(requests.last.url.queryParameters, {'sort': 'most', 'limit': '10'});
    expect(most, isEmpty);
  });

  test('playlists CRUD and track append hit the playlist endpoints', () async {
    answer(200, {
      'playlists': [
        {
          'name': 'Road Trip',
          'trackCount': 2,
          'missingCount': 1,
          'durationMs': 120000,
          'coverSerial': '',
          'coverPath': 'shared/a.flac',
          'updatedAt': '2026-05-01T10:00:00Z',
        },
      ],
    });
    final list = await MusicService.listPlaylists();
    expect(requests.last.method, 'GET');
    expect(requests.last.url.path, '$apiBasePath/music/playlists');
    expect(list.single.name, 'Road Trip');
    expect(list.single.missingCount, 1);

    answer(201, {
      'name': 'Road Trip',
      'trackCount': 1,
      'missingCount': 0,
      'durationMs': 60000,
      'tracks': [
        {
          'serial': '',
          'relPath': 'shared/a.flac',
          'rawPath': '../../../shared/a.flac',
          'missing': false,
          'title': 'Alpha',
          'artist': 'Ann',
          'durationMs': 60000,
        },
      ],
    });
    final created = await MusicService.createPlaylist(
      'Road Trip',
      tracks: const [(serial: '', relPath: 'shared/a.flac')],
    );
    expect(requests.last.method, 'POST');
    expect(requests.last.url.path, '$apiBasePath/music/playlists');
    expect(created.tracks.single.title, 'Alpha');

    answer(200, {'name': 'Road Trip', 'trackCount': 1, 'tracks': []});
    await MusicService.getPlaylist('Road Trip');
    expect(requests.last.method, 'GET');
    expect(requests.last.url.path, '$apiBasePath/music/playlists/Road%20Trip');

    answer(200, {'name': 'Highway', 'trackCount': 1, 'tracks': []});
    final updated = await MusicService.updatePlaylist(
      'Road Trip',
      newName: 'Highway',
      tracks: const [(serial: '', relPath: 'shared/a.flac')],
    );
    expect(requests.last.method, 'PUT');
    expect(requests.last.url.path, '$apiBasePath/music/playlists/Road%20Trip');
    expect(updated.name, 'Highway');

    answer(200, {'name': 'Highway', 'trackCount': 2, 'tracks': []});
    await MusicService.addTracksToPlaylist('Highway', const [
      (serial: '', relPath: 'shared/b.flac'),
    ]);
    expect(requests.last.method, 'POST');
    expect(
      requests.last.url.path,
      '$apiBasePath/music/playlists/Highway/tracks',
    );

    answer(204, null);
    await MusicService.deletePlaylist('Highway');
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.path, '$apiBasePath/music/playlists/Highway');
  });

  test('lists composers, works, work detail, and person detail', () async {
    answer(200, {
      'composers': [
        {
          'name': 'Ludwig van Beethoven',
          'sortName': 'Beethoven, Ludwig van',
          'workCount': 2,
          'recordingCount': 3,
          'trackCount': 12,
        },
      ],
      'total': 1,
    });
    final composers = await MusicService.listComposers();
    expect(requests.last.url.path, '$apiBasePath/music/composers');
    expect(composers.single.name, 'Ludwig van Beethoven');

    answer(200, {
      'works': [
        {
          'workKey': 'mb:sym5',
          'title': 'Symphony No. 5 in C minor, Op. 67',
          'composer': 'Ludwig van Beethoven',
          'catalogNo': 'Op. 67',
          'recordingCount': 2,
          'trackCount': 8,
        },
      ],
      'total': 1,
    });
    final works = await MusicService.listWorks(
      composer: 'Ludwig van Beethoven',
    );
    expect(requests.last.url.path, '$apiBasePath/music/works');
    expect(
      requests.last.url.queryParameters['composer'],
      'Ludwig van Beethoven',
    );
    expect(works.single.workKey, 'mb:sym5');

    answer(200, {
      'workKey': 'mb:sym5',
      'title': 'Symphony No. 5 in C minor, Op. 67',
      'composer': 'Ludwig van Beethoven',
      'recordings': [
        {
          'recordingKey': 'rec-1',
          'albumTitle': 'Symphonies 5 & 7',
          'year': 1963,
          'conductor': 'Herbert von Karajan',
          'movements': [
            {
              'relPath': 'sym5/01.flac',
              'title': 'I. Allegro con brio',
              'movementName': 'I. Allegro con brio',
              'movementNo': 1,
            },
          ],
        },
      ],
    });
    final detail = await MusicService.getWork('mb:sym5');
    expect(requests.last.url.path, '$apiBasePath/music/works/mb:sym5');
    expect(detail.recordings.single.movements.single.movementNo, 1);

    answer(200, {
      'name': 'Leonard Bernstein',
      'roles': ['composer', 'conductor'],
      'worksComposed': [],
      'recordingsPerformed': [],
      'albums': [],
    });
    final person = await MusicService.getPerson('Leonard Bernstein');
    expect(
      requests.last.url.path,
      '$apiBasePath/music/people/Leonard%20Bernstein',
    );
    expect(person.roles, ['composer', 'conductor']);
  });
}

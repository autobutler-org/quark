import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_artist.dart';
import 'package:quark/models/music_genre.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/music_config.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_widgets/quark_widgets.dart' show UploadTarget;
import 'package:shared_preferences/shared_preferences.dart';

PendingUpload _file(String name) =>
    PendingUpload(relativeDir: '', name: name, build: () async => null);

StorageDevice _drive(String name, {String serial = ''}) => StorageDevice(
  name: name,
  devicePath: '',
  mountPoint: serial.isEmpty ? '/' : '/media/$serial',
  fileSystem: '',
  totalBytes: 0,
  usedBytes: 0,
  availableBytes: 0,
  isInternal: serial.isEmpty,
  isEnabled: true,
  serial: serial,
);

/// The Music page's state (#3283): loading the library, filtering songs by
/// genre, fetching again on `music_library_changed`, and a search that
/// fails.
void main() {
  late List<MusicTrack> library;
  late List<MusicHistoryEntry> recentHistory;
  late List<MusicHistoryEntry> mostHistory;
  late List<({String? albumKey, String? artist, String? genre})> trackCalls;
  late int historyCalls;
  late Object? failure;
  late Object? historyFailure;
  late Object? searchFailure;
  late StreamController<FileEvent> events;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    library = const [
      MusicTrack(relPath: 'a.mp3', title: 'So What', genre: 'Jazz'),
      MusicTrack(relPath: 'b.mp3', title: 'Paranoid', genre: 'Metal'),
    ];
    recentHistory = const [];
    mostHistory = const [];
    trackCalls = [];
    historyCalls = 0;
    failure = null;
    historyFailure = null;
    searchFailure = null;
    events = StreamController<FileEvent>.broadcast();
  });
  tearDown(() => events.close());

  MusicController build({String? albumKey, String? artist}) {
    final controller = MusicController(
      albumKey: albumKey,
      artist: artist,
      listTracks: ({albumKey, artist, genre}) async {
        trackCalls.add((albumKey: albumKey, artist: artist, genre: genre));
        final f = failure;
        if (f != null) throw f;
        return [
          for (final t in library)
            if (genre == null || t.genre == genre) t,
        ];
      },
      listAlbums: ({artist}) async => const [MusicAlbum(key: 'k', title: 'X')],
      listArtists: () async => const [MusicArtist(name: 'Miles Davis')],
      listGenres: () async => const [MusicGenre(name: 'Jazz', trackCount: 1)],
      listHistory: ({sort = MusicHistorySort.recent, limit}) async {
        historyCalls++;
        final f = historyFailure;
        if (f != null) throw f;
        return sort == MusicHistorySort.recent ? recentHistory : mostHistory;
      },
      listPlaylists: () async => const [],
      status: () async => const MusicStatus(trackCount: 2),
      search: (query) async {
        final f = searchFailure;
        if (f != null) throw f;
        final MusicSearchHit hit = (track: library.first, snippet: query);
        return [hit];
      },
      events: events.stream,
      searchDelay: Duration.zero,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('loads the whole library', () async {
    final controller = build();
    await controller.refresh();

    expect(controller.tracks, hasLength(2));
    expect(controller.albums.single.key, 'k');
    expect(controller.artists.single.name, 'Miles Davis');
    expect(controller.genres.single.name, 'Jazz');
    expect(controller.status?.trackCount, 2);
    expect(controller.error, isNull);
  });

  test(
    'drops blank-named albums, artists and genres but keeps the songs',
    () async {
      const untagged = MusicTrack(relPath: 'untagged.mp3', title: 'untagged');
      final controller = MusicController(
        listTracks: ({albumKey, artist, genre}) async => const [untagged],
        listAlbums: ({artist}) async => const [
          MusicAlbum(key: 'blank', title: ''),
          MusicAlbum(key: 'space', title: '  '),
          MusicAlbum(key: 'k', title: 'X'),
        ],
        listArtists: () async => const [
          MusicArtist(name: ''),
          MusicArtist(name: ' '),
          MusicArtist(name: 'Miles Davis'),
        ],
        listGenres: () async => const [
          MusicGenre(name: '', trackCount: 1),
          MusicGenre(name: '\t', trackCount: 1),
          MusicGenre(name: 'Jazz', trackCount: 1),
        ],
        listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
            const [],
        listPlaylists: () async => const [],
        status: () async => const MusicStatus(trackCount: 1),
        events: events.stream,
      );
      addTearDown(controller.dispose);
      await controller.refresh();

      expect(controller.albums.single.key, 'k');
      expect(controller.artists.single.name, 'Miles Davis');
      expect(controller.genres.single.name, 'Jazz');
      expect(controller.tracks.single.title, 'untagged');
    },
  );

  test("an album lists only its tracks", () async {
    final controller = build(albumKey: 'kob');
    await controller.refresh();

    expect(trackCalls.single.albumKey, 'kob');
    expect(controller.albums, isEmpty);
    expect(controller.artists, isEmpty);
    expect(controller.status, isNull);
  });

  test('an artist lists their albums and tracks', () async {
    final controller = build(artist: 'Miles Davis');
    await controller.refresh();

    expect(trackCalls.single.artist, 'Miles Davis');
    expect(controller.albums.single.key, 'k');
    expect(controller.genres, isEmpty);
  });

  test('filters the songs by genre and clears the filter', () async {
    final controller = build();
    await controller.refresh();

    await controller.filterGenre('Jazz');
    expect(controller.genre, 'Jazz');
    expect([for (final t in controller.tracks) t.title], ['So What']);

    await controller.filterGenre(null);
    expect(controller.tracks, hasLength(2));
  });

  test('a failed refresh keeps what it had', () async {
    final controller = build();
    await controller.refresh();
    failure = ApiException(500, 'list');
    await controller.refresh();

    expect(controller.tracks, hasLength(2));
    expect(controller.error, isA<ApiException>());
  });

  test('music_library_changed fetches again', () async {
    final controller = build();
    await controller.refresh();
    library = const [MusicTrack(relPath: 'c.mp3', title: 'Blue in Green')];

    events.add(const FileEvent(kind: 'upload', path: 'c.mp3'));
    await pumpEventQueue();
    expect(trackCalls, hasLength(1));

    events.add(const FileEvent(kind: 'music_library_changed', path: ''));
    await pumpEventQueue();
    expect(trackCalls, hasLength(2));
    expect(controller.tracks.single.title, 'Blue in Green');
  });

  test('searches, and an empty query ends the search', () async {
    final controller = build();
    controller.search(' so ');
    expect(controller.isSearching, isTrue);
    await pumpEventQueue();

    expect(controller.query, 'so');
    expect(controller.isSearching, isFalse);
    expect(controller.results.single.track.title, 'So What');

    controller.search('');
    expect(controller.results, isEmpty);
    expect(controller.isSearching, isFalse);
  });

  test("a failed search keeps its error for the page", () async {
    searchFailure = ApiException(500, 'search music');
    final controller = build();
    controller.search('so');
    await pumpEventQueue();

    expect(controller.results, isEmpty);
    expect(controller.searchError, same(searchFailure));
  });

  test('a rescan lists the library again', () async {
    var scansQueued = 0;
    final controller = MusicController(
      listTracks: ({albumKey, artist, genre}) async => const [],
      listAlbums: ({artist}) async => const [],
      listArtists: () async => const [],
      listGenres: () async => const [],
      listHistory: ({sort = MusicHistorySort.recent, limit}) async => const [],
      listPlaylists: () async => const [],
      status: () async => MusicStatus(scanJobId: scansQueued > 0 ? 4 : null),
      rescan: () async => scansQueued++,
      events: events.stream,
    );
    addTearDown(controller.dispose);

    expect(await controller.rescan(), isNull);
    expect(scansQueued, 1);
    expect(controller.status?.isScanning, isTrue);
  });

  test('loads recentlyPlayed and mostPlayed only for full library', () async {
    recentHistory = [MusicHistoryEntry(track: library.last, playCount: 1)];
    mostHistory = [MusicHistoryEntry(track: library.first, playCount: 4)];

    final full = build();
    await full.refresh();
    expect(full.recentlyPlayed.single.track.title, 'Paranoid');
    expect(full.mostPlayed.single.track.title, 'So What');
    expect(full.mostPlayed.single.playCount, 4);
    expect(historyCalls, 2);

    final album = build(albumKey: 'kob');
    await album.refresh();
    expect(album.recentlyPlayed, isEmpty);
    expect(album.mostPlayed, isEmpty);
    expect(historyCalls, 2);

    final artist = build(artist: 'Miles Davis');
    await artist.refresh();
    expect(artist.recentlyPlayed, isEmpty);
    expect(artist.mostPlayed, isEmpty);
    expect(historyCalls, 2);
  });

  test('a history error does not fail library refresh', () async {
    recentHistory = [MusicHistoryEntry(track: library.first, playCount: 2)];
    mostHistory = [MusicHistoryEntry(track: library.last, playCount: 3)];
    final controller = build();
    await controller.refresh();

    historyFailure = ApiException(500, 'history');
    await controller.refresh();

    expect(controller.error, isNull);
    expect(controller.tracks, hasLength(2));
    expect(controller.recentlyPlayed.single.track.title, 'So What');
    expect(controller.mostPlayed.single.playCount, 3);
  });

  test('creates, renames, and deletes playlists', () async {
    final stored = <MusicPlaylistSummary>[];
    final controller = MusicController(
      listTracks: ({albumKey, artist, genre}) async => const [],
      listAlbums: ({artist}) async => const [],
      listArtists: () async => const [],
      listGenres: () async => const [],
      listHistory: ({sort = MusicHistorySort.recent, limit}) async => const [],
      listPlaylists: () async => List.of(stored),
      createPlaylist: (name, {tracks}) async {
        stored.add(MusicPlaylistSummary(name: name, trackCount: 0));
        return MusicPlaylist(name: name);
      },
      updatePlaylist: (name, {newName, tracks}) async {
        final idx = stored.indexWhere((p) => p.name == name);
        if (idx >= 0 && newName != null) {
          stored[idx] = MusicPlaylistSummary(name: newName, trackCount: 0);
        }
        return MusicPlaylist(name: newName ?? name);
      },
      deletePlaylist: (name) async {
        stored.removeWhere((p) => p.name == name);
      },
      status: () async => const MusicStatus(trackCount: 0),
      events: events.stream,
    );
    addTearDown(controller.dispose);

    expect(await controller.createPlaylist('Road Trip'), isNull);
    expect(controller.playlists.map((p) => p.name), ['Road Trip']);

    expect(await controller.renamePlaylist('Road Trip', 'Mix'), isNull);
    expect(controller.playlists.map((p) => p.name), ['Mix']);

    expect(await controller.deletePlaylist('Mix'), isNull);
    expect(controller.playlists, isEmpty);
  });

  /// Upload music from the empty music library (#6085), with fake folders,
  /// queue and drives.
  group('uploadMusic', () {
    late List<(String, String, String?)> folders;
    late List<({List<String> names, String path, String? serial})> sent;
    late StreamController<UploadBatchResult> results;
    late List<StorageDevice> drives;
    late Object? folderFailure;
    late int refreshCount;

    setUp(() {
      folders = [];
      sent = [];
      drives = [_drive('Quark')];
      folderFailure = null;
      refreshCount = 0;
      results = StreamController<UploadBatchResult>.broadcast();
      addTearDown(results.close);
    });

    MusicController uploadController({bool isAdmin = true, String? username}) {
      final c = MusicController(
        listTracks: ({albumKey, artist, genre}) async {
          refreshCount++;
          return const [];
        },
        listAlbums: ({artist}) async => const [],
        listArtists: () async => const [],
        listGenres: () async => const [],
        listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
            const [],
        listPlaylists: () async => const [],
        status: () async => const MusicStatus(trackCount: 0),
        events: events.stream,
        listUploadDrives: () async => drives,
        isAdmin: () => isAdmin,
        currentUsername: () => username,
        createFolder: (path, name, {serial}) async {
          final f = folderFailure;
          if (f != null) throw f;
          folders.add((path, name, serial));
        },
        enqueueUploads:
            ({required uploads, required uploadPath, serial, note}) =>
                sent.add((
                  names: [for (final u in uploads) u.name],
                  path: uploadPath,
                  serial: serial,
                )),
        uploadResults: results.stream,
      );
      addTearDown(c.dispose);
      return c;
    }

    Future<UploadTarget?> noChoice(
      List<UploadTarget> targets,
      UploadTarget initial,
      String? notice,
    ) async => fail('one drive needs no choice');

    test(
      'makes the Music folder and sends every supported audio format',
      () async {
        final c = uploadController();
        final outcome = await c.uploadMusic([
          _file('01.mp3'),
          _file('02.FLAC'),
          _file('03.m4a'),
          _file('04.aac'),
          _file('05.ogg'),
          _file('06.opus'),
          _file('07.wav'),
          _file('08.WMA'),
        ], chooseDrive: noChoice);

        expect(outcome, (uploaded: 8, refused: 0));
        expect(folders, [('', MusicConfig.folderName, null)]);
        expect(sent, hasLength(1));
        expect(sent.single.names, [
          '01.mp3',
          '02.FLAC',
          '03.m4a',
          '04.aac',
          '05.ogg',
          '06.opus',
          '07.wav',
          '08.WMA',
        ]);
        expect(sent.single.path, '/Music');
        expect(sent.single.serial, isNull);
      },
    );

    test(
      'a non-admin uploads into users/<name>/Music on built-in storage',
      () async {
        drives = [_drive('Quark'), _drive('Stick', serial: 'S1')];
        final c = uploadController(isAdmin: false, username: 'ada');
        final outcome = await c.uploadMusic([
          _file('song.mp3'),
        ], chooseDrive: noChoice);

        expect(outcome, (uploaded: 1, refused: 0));
        expect(folders, [('/users/ada', 'Music', null)]);
        expect(sent.single.path, '/users/ada/Music');
        expect(sent.single.serial, isNull);
      },
    );

    test('skips non-audio files and .m4b audiobooks', () async {
      final c = uploadController();
      final outcome = await c.uploadMusic([
        _file('song.mp3'),
        _file('book.m4b'),
        _file('cover.jpg'),
        _file('notes'),
      ], chooseDrive: noChoice);

      expect(outcome, (uploaded: 1, refused: 3));
      expect(sent.single.names, ['song.mp3']);
      expect(
        Errors.notMusic(3),
        "3 files aren't supported audio files, so they weren't uploaded. "
        'Music files are MP3, FLAC, M4A, AAC, OGG, OPUS, WAV, or WMA.',
      );
      expect(MusicConfig.isMusic('book.m4b'), isFalse);
      expect(MusicConfig.isMusic('BOOK.M4B'), isFalse);
    });

    test('only unsupported files sends nothing and makes no folder', () async {
      final c = uploadController();
      final outcome = await c.uploadMusic([
        _file('book.m4b'),
        _file('cover.png'),
      ], chooseDrive: noChoice);

      expect(outcome, (uploaded: 0, refused: 2));
      expect(folders, isEmpty);
      expect(sent, isEmpty);
    });

    test(
      'asks which drive for an admin with two drives, starting on built-in',
      () async {
        drives = [_drive('Music stick', serial: 'USB-MUSIC'), _drive('Quark')];
        final c = uploadController();
        UploadTarget? offered;
        final outcome = await c.uploadMusic(
          [_file('song.flac')],
          chooseDrive: (targets, initial, _) async {
            offered = initial;
            return targets.firstWhere((t) => t.serial == 'USB-MUSIC');
          },
        );

        expect(offered!.serial, '');
        expect(outcome, (uploaded: 1, refused: 0));
        expect(folders, [('', 'Music', 'USB-MUSIC')]);
        expect(sent.single.serial, 'USB-MUSIC');
      },
    );

    test('closing the drive picker sends nothing', () async {
      drives = [_drive('Quark'), _drive('Stick', serial: 'S1')];
      final c = uploadController();
      final outcome = await c.uploadMusic([
        _file('song.mp3'),
      ], chooseDrive: (_, _, _) async => null);

      expect(outcome, isNull);
      expect(folders, isEmpty);
      expect(sent, isEmpty);
    });

    test('folder creation failure stops the upload', () async {
      folderFailure = const ApiException(500, 'Failed to create folder');
      final c = uploadController();

      await expectLater(
        c.uploadMusic([_file('song.mp3')], chooseDrive: noChoice),
        throwsA(isA<ApiException>()),
      );
      expect(sent, isEmpty);
    });

    test('reports completion and refreshes when uploads succeed', () async {
      final c = uploadController();
      final reports = <String>[];
      c.uploadReports.listen(reports.add);

      // An unrelated upload batch does not report or refresh here.
      results.add(const UploadBatchResult(total: 1, completed: 1, failed: 0));
      await pumpEventQueue();
      expect(reports, isEmpty);
      expect(refreshCount, 0);

      await c.uploadMusic([
        _file('a.mp3'),
        _file('b.flac'),
      ], chooseDrive: noChoice);
      results.add(const UploadBatchResult(total: 2, completed: 2, failed: 0));
      await pumpEventQueue();
      expect(reports, ['Uploaded 2 songs.']);
      expect(refreshCount, 1);
    });

    test('a failed upload reports through Errors.musicNotUploaded', () async {
      final c = uploadController();
      final reports = <String>[];
      c.uploadReports.listen(reports.add);

      await c.uploadMusic([
        _file('a.mp3'),
        _file('b.flac'),
      ], chooseDrive: noChoice);
      results.add(
        UploadBatchResult(
          total: 2,
          completed: 2,
          failed: 1,
          firstError: Errors.fileNameTaken,
        ),
      );
      await pumpEventQueue();
      expect(reports, [
        Errors.musicNotUploaded(
          failed: 1,
          total: 2,
          reason: Errors.fileNameTaken,
        ),
      ]);
      expect(
        reports.single,
        "Couldn't upload 1 of 2 songs. There's already a file with that name "
        'here.',
      );
    });
  });
}

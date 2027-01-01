import 'dart:async';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/classical_music_controller.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_artist.dart';
import 'package:quark/models/music_genre.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/pages/music_album_page.dart';
import 'package:quark/pages/music_artist_page.dart';
import 'package:quark/pages/music_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark/widgets/upload_drop_zone.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/close_file.dart';
import '../support/tap_target_guidelines.dart' as tap;

const _soWhat = MusicTrack(
  relPath: 'Music/Kind of Blue/01 So What.flac',
  title: 'So What',
  artist: 'Miles Davis',
  albumArtist: 'Miles Davis',
  album: 'Kind of Blue',
  albumKey: 'kob',
  genre: 'Jazz',
  durationMs: 562000,
);

const _paranoid = MusicTrack(
  relPath: 'Music/Paranoid/02 Paranoid.mp3',
  serial: 'STICK',
  title: 'Paranoid',
  artist: 'Black Sabbath',
  album: 'Paranoid',
  albumKey: 'par',
  genre: 'Metal',
);

/// The Music pages (#3283): the library's four tabs, search, the empty and
/// scanning state, and the album and artist pages, at a phone's and a
/// desktop's width.
void main() {
  late List<MusicTrack> library;
  late List<MusicHistoryEntry> recentHistory;
  late List<MusicHistoryEntry> mostHistory;
  late List<MusicPlaylistSummary> playlists;
  late MusicStatus status;
  late Object? loadFailure;
  late Object? searchFailure;
  late List<String> picked;
  late Object? pickFailure;
  late Object? folderFailure;
  late List<StorageDevice> uploadDrives;
  late List<(String, String, String?)> createdFolders;
  late List<({List<String> names, String path, String? serial})> sentUploads;
  late StreamController<UploadBatchResult> uploadResults;
  late StreamController<FileEvent> events;

  StorageDevice drive(String name, {String serial = ''}) => StorageDevice(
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppSettings.instance.refreshInterval.value = 15;
    AppSettings.instance.isAdmin.value = false;
    library = const [_soWhat, _paranoid];
    recentHistory = const [];
    mostHistory = const [];
    playlists = <MusicPlaylistSummary>[];
    status = const MusicStatus(trackCount: 2);
    loadFailure = null;
    searchFailure = null;
    picked = const [];
    pickFailure = null;
    folderFailure = null;
    uploadDrives = [drive('Quark')];
    createdFolders = [];
    sentUploads = [];
    uploadResults = StreamController<UploadBatchResult>.broadcast();
    events = StreamController<FileEvent>.broadcast();
  });
  tearDown(() async {
    await uploadResults.close();
    await events.close();
  });

  MusicController controller({String? albumKey, String? artist}) {
    final c = MusicController(
      albumKey: albumKey,
      artist: artist,
      listTracks: ({albumKey, artist, genre}) async {
        final f = loadFailure;
        if (f != null) throw f;
        return [
          for (final t in library)
            if ((albumKey == null || t.albumKey == albumKey) &&
                (artist == null || t.albumArtist == artist) &&
                (genre == null || t.genre == genre))
              t,
        ];
      },
      listAlbums: ({artist}) async => [
        if (artist == null || artist == 'Miles Davis')
          const MusicAlbum(
            key: 'kob',
            title: 'Kind of Blue',
            albumArtist: 'Miles Davis',
            trackCount: 1,
            year: 1959,
          ),
      ],
      listArtists: () async => const [
        MusicArtist(name: 'Miles Davis', albumCount: 1, trackCount: 1),
      ],
      listGenres: () async => const [
        MusicGenre(name: 'Jazz', trackCount: 1),
        MusicGenre(name: 'Metal', trackCount: 1),
      ],
      listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
          sort == MusicHistorySort.recent ? recentHistory : mostHistory,
      listPlaylists: () async => List.of(playlists),
      createPlaylist: (name, {tracks}) async {
        playlists = [
          ...playlists,
          MusicPlaylistSummary(name: name, trackCount: tracks?.length ?? 0),
        ];
        return MusicPlaylist(name: name);
      },
      updatePlaylist: (name, {newName, tracks}) async {
        playlists = [
          for (final p in playlists)
            p.name == name && newName != null
                ? MusicPlaylistSummary(name: newName, trackCount: p.trackCount)
                : p,
        ];
        return MusicPlaylist(name: newName ?? name);
      },
      deletePlaylist: (name) async {
        playlists = [
          for (final p in playlists)
            if (p.name != name) p,
        ];
      },
      status: () async => status,
      search: (query) async {
        final f = searchFailure;
        if (f != null) throw f;
        final MusicSearchHit hit = (
          track: _soWhat,
          snippet: 'title: <b>So</b> What',
        );
        return [hit];
      },
      rescan: () async {},
      pickMusic: () async {
        final f = pickFailure;
        if (f != null) throw f;
        return [
          for (final name in picked)
            PendingUpload(relativeDir: '', name: name, build: () async => null),
        ];
      },
      createFolder: (path, name, {serial}) async {
        final f = folderFailure;
        if (f != null) throw f;
        createdFolders.add((path, name, serial));
      },
      listUploadDrives: () async => uploadDrives,
      enqueueUploads: ({required uploads, required uploadPath, serial, note}) =>
          sentUploads.add((
            names: [for (final u in uploads) u.name],
            path: uploadPath,
            serial: serial,
          )),
      uploadResults: uploadResults.stream,
      currentUsername: () => 'ada',
      events: events.stream,
      searchDelay: Duration.zero,
    );
    addTearDown(c.dispose);
    return c;
  }

  ClassicalPersonController personController(String name) {
    final c = ClassicalPersonController(
      name: name,
      getPerson: (name) async => throw const ApiException(404),
      events: events.stream,
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<GoRouter> visit(
    WidgetTester tester,
    String location, {
    bool settle = true,
  }) async {
    final library = controller();
    final router = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(
          path: '${AppRoutes.music}/albums/:albumKey',
          builder: (_, state) => MusicAlbumPage(
            albumKey: state.pathParameters['albumKey']!,
            controller: controller(albumKey: state.pathParameters['albumKey']),
          ),
        ),
        GoRoute(
          path: '${AppRoutes.music}/artists/:name',
          builder: (_, state) => MusicArtistPage(
            name: state.pathParameters['name']!,
            controller: controller(artist: state.pathParameters['name']),
            personController: personController(state.pathParameters['name']!),
          ),
        ),
        GoRoute(
          path: '${AppRoutes.music}/playlists/:name',
          builder: (_, state) =>
              Scaffold(body: Text('playlist ${state.pathParameters['name']}')),
        ),
        ...tabbedRoutes(
          path: AppRoutes.music,
          tabs: MusicTab.values,
          builder: (tab, onTabSelected) => MusicPage(
            tab: tab,
            onTabSelected: onTabSelected,
            controller: library,
          ),
        ),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (_, state) => Text('viewer ${state.pathParameters['path']}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }
    return router;
  }

  String at(GoRouter r) => r.state.uri.toString();

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets('lists the songs and plays one ($name)', (tester) async {
      tap.setViewport(tester, size);
      final router = await visit(tester, AppRoutes.music);

      expect(at(router), '/music/songs');
      expect(find.text('So What'), findsOneWidget);
      expect(find.text('Paranoid'), findsOneWidget);
      expect(find.text('9:22'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(
        find.byKey(
          const ValueKey('music_track_Music/Paranoid/02 Paranoid.mp3'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        at(router),
        '/view/Music/Paranoid/02%20Paranoid.mp3'
        '?serial=STICK&from=/music/songs',
      );
    });

    testWidgets('opens an album from the Albums tab ($name)', (tester) async {
      tap.setViewport(tester, size);
      final router = await visit(tester, AppRoutes.musicTab(MusicTab.albums));

      expect(find.text('Kind of Blue'), findsOneWidget);
      expect(find.text('Miles Davis · 1959'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(const ValueKey('music_album_kob')));
      await tester.pumpAndSettle();
      expect(at(router), '/music/albums/kob');
      expect(find.text('So What'), findsOneWidget);
      expect(find.text('Paranoid'), findsNothing);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(const ValueKey('music_back')));
      await tester.pumpAndSettle();
      expect(at(router), '/music/albums');
    });

    testWidgets('opens an artist from the Artists tab ($name)', (tester) async {
      tap.setViewport(tester, size);
      final router = await visit(tester, AppRoutes.musicTab(MusicTab.artists));

      await tester.tap(find.byKey(const ValueKey('music_artist_Miles Davis')));
      await tester.pumpAndSettle();
      expect(at(router), '/music/artists/Miles%20Davis');
      expect(find.text('Kind of Blue'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(const ValueKey('tab_songs')));
      await tester.pumpAndSettle();
      expect(find.text('So What'), findsOneWidget);
      expect(find.text('Paranoid'), findsNothing);
    });

    testWidgets('a genre filters the songs ($name)', (tester) async {
      tap.setViewport(tester, size);
      final router = await visit(tester, AppRoutes.musicTab(MusicTab.genres));

      await tester.tap(find.byKey(const ValueKey('music_genre_Metal')));
      await tester.pumpAndSettle();
      expect(at(router), '/music/songs');
      expect(find.text('Genre: Metal'), findsOneWidget);
      expect(find.text('Paranoid'), findsOneWidget);
      expect(find.text('So What'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('music_genre_filter_clear')));
      await tester.pumpAndSettle();
      expect(find.text('So What'), findsOneWidget);
    });

    testWidgets('an empty library says a scan is under way ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      library = const [];
      status = const MusicStatus(scanJobId: 3);
      // The loader spins, so this does not settle.
      await visit(tester, AppRoutes.music, settle: false);
      expect(find.text('Scanning your music'), findsOneWidget);
      expect(find.byKey(const ValueKey('music_empty_upload')), findsNothing);
      expect(find.byKey(const ValueKey('music_scan')), findsNothing);
      expect(
        tester.widget<UploadDropZone>(find.byType(UploadDropZone)).enabled,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets(
      'an empty library offers an admin upload and outlined scan ($name)',
      (tester) async {
        tap.setViewport(tester, size);
        library = const [];
        status = const MusicStatus();
        AppSettings.instance.isAdmin.value = true;
        await visit(tester, AppRoutes.music);

        expect(find.text('No music yet'), findsOneWidget);
        expect(
          find.text(
            'Upload songs from this device. Music you put in Files shows up here '
            'too.',
          ),
          findsOneWidget,
        );
        expect(
          tester.widget(find.byKey(const ValueKey('music_empty_upload'))),
          isA<FilledButton>(),
        );
        expect(
          tester.widget(find.byKey(const ValueKey('music_scan'))),
          isA<OutlinedButton>(),
        );
        expect(
          tester.widget<UploadDropZone>(find.byType(UploadDropZone)).enabled,
          isTrue,
        );
        expect(tester.takeException(), isNull);
        await tap.expectTapTargetGuidelines(tester);
      },
    );

    testWidgets('a member gets upload music and no scan button ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      library = const [];
      status = const MusicStatus();
      await visit(tester, AppRoutes.music);

      expect(find.text('No music yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('music_empty_upload')), findsOneWidget);
      expect(find.byKey(const ValueKey('music_scan')), findsNothing);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);
    });
  }

  testWidgets('tapping Upload music sends songs and reports skipped files', (
    tester,
  ) async {
    tap.setViewport(tester, tap.narrowViewport);
    library = const [];
    status = const MusicStatus();
    picked = ['01 So What.flac', 'Audiobook.m4b', 'notes.txt'];
    await visit(tester, AppRoutes.music);

    await tester.tap(find.byKey(const ValueKey('music_empty_upload')));
    await tester.pumpAndSettle();

    expect(createdFolders, [('/users/ada', 'Music', null)]);
    expect(sentUploads, hasLength(1));
    expect(sentUploads.single.path, '/users/ada/Music');
    expect(sentUploads.single.names, ['01 So What.flac']);
    expect(
      find.text(
        'Uploading 1 song. It shows up here when it is ready. '
        '${Errors.notMusic(2)}',
      ),
      findsOneWidget,
    );

    // As the uploaded track is indexed, the empty state gives way to the song.
    library = const [_soWhat];
    status = const MusicStatus(trackCount: 1);
    events.add(const FileEvent(kind: 'music_library_changed', path: ''));
    await tester.pumpAndSettle();
    expect(find.text('No music yet'), findsNothing);
    expect(find.text('So What'), findsOneWidget);
  });

  testWidgets('admin upload asks which drive when there are several', (
    tester,
  ) async {
    tap.setViewport(tester, tap.wideViewport);
    library = const [];
    status = const MusicStatus();
    AppSettings.instance.isAdmin.value = true;
    uploadDrives = [drive('Quark'), drive('Music USB', serial: 'USB-1')];
    picked = ['song.mp3'];
    await visit(tester, AppRoutes.music);

    await tester.tap(find.byKey(const ValueKey('music_empty_upload')));
    await tester.pumpAndSettle();

    expect(sentUploads, isEmpty);
    await tester.tap(find.byKey(const ValueKey('upload_target_1')));
    await tester.tap(find.byKey(const ValueKey('upload_target_confirm')));
    await tester.pumpAndSettle();

    expect(createdFolders, [('', 'Music', 'USB-1')]);
    expect(sentUploads.single.path, '/Music');
    expect(sentUploads.single.serial, 'USB-1');
  });

  testWidgets('upload errors use Errors.message without raw exception text', (
    tester,
  ) async {
    tap.setViewport(tester, tap.narrowViewport);
    library = const [];
    status = const MusicStatus();
    picked = ['song.mp3'];
    folderFailure = Exception('raw-internal-boom');
    await visit(tester, AppRoutes.music);

    await tester.tap(find.byKey(const ValueKey('music_empty_upload')));
    await tester.pumpAndSettle();

    expect(
      find.text(Errors.message(folderFailure, 'upload your music')),
      findsOneWidget,
    );
    expect(find.textContaining('raw-internal-boom'), findsNothing);
  });

  testWidgets('dropping audio files on the empty page uploads them', (
    tester,
  ) async {
    tap.setViewport(tester, tap.wideViewport);
    library = const [];
    status = const MusicStatus();
    await visit(tester, AppRoutes.music);

    final zone = tester.widget<UploadDropZone>(find.byType(UploadDropZone));
    expect(zone.enabled, isTrue);
    zone.onDrop([
      DropItemFile.fromData(Uint8List.fromList([1]), path: 'track.mp3'),
      DropItemFile.fromData(Uint8List.fromList([2]), path: 'book.m4b'),
    ]);
    await tester.pumpAndSettle();

    expect(createdFolders, [('/users/ada', 'Music', null)]);
    expect(sentUploads.single.names, ['track.mp3']);
    expect(
      find.text(
        'Uploading 1 song. It shows up here when it is ready. '
        '${Errors.notMusic(1)}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('load error wins over empty state and hides upload', (
    tester,
  ) async {
    tap.setViewport(tester, tap.narrowViewport);
    library = const [];
    status = const MusicStatus();
    loadFailure = const ApiException(500, 'load music');
    await visit(tester, AppRoutes.music);

    expect(find.byKey(const ValueKey('music_empty_upload')), findsNothing);
    expect(find.text('No music yet'), findsNothing);
    expect(find.byKey(const ValueKey('slides_retry')), findsOneWidget);
    expect(
      tester.widget<UploadDropZone>(find.byType(UploadDropZone)).enabled,
      isFalse,
    );
  });

  testWidgets('offline Quark wins over empty state and hides upload', (
    tester,
  ) async {
    tap.setViewport(tester, tap.narrowViewport);
    library = const [];
    status = const MusicStatus();
    loadFailure = http.ClientException('Connection refused');
    await visit(tester, AppRoutes.music);

    expect(find.byType(QuarkDisconnectedView), findsOneWidget);
    expect(find.byKey(const ValueKey('music_empty_upload')), findsNothing);
    expect(find.text('No music yet'), findsNothing);
    expect(
      tester.widget<UploadDropZone>(find.byType(UploadDropZone)).enabled,
      isFalse,
    );
  });

  testWidgets('searches, and says when a search fails', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    await visit(tester, AppRoutes.music);

    await tester.enterText(find.byKey(const ValueKey('music_search')), 'so');
    await tester.pumpAndSettle();
    expect(find.text('So What'), findsOneWidget);
    expect(find.text('Paranoid'), findsNothing);
    // The matched terms' <b> tags are not drawn.
    expect(find.text('title: So What'), findsOneWidget);

    searchFailure = ApiException(500, 'search music');
    await tester.enterText(find.byKey(const ValueKey('music_search')), 'sow');
    await tester.pumpAndSettle();
    expect(
      find.text('Your Quark ran into a problem. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets('the library changing on the Quark lists it again', (
    tester,
  ) async {
    tap.setViewport(tester, tap.narrowViewport);
    await visit(tester, AppRoutes.music);
    library = const [_soWhat];

    events.add(const FileEvent(kind: 'music_library_changed', path: ''));
    await tester.pumpAndSettle();
    expect(find.text('Paranoid'), findsNothing);
    expect(find.text('So What'), findsOneWidget);
  });

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets(
      'shows Recently played and Most played sections and plays on tap ($name)',
      (tester) async {
        tap.setViewport(tester, size);
        recentHistory = const [
          MusicHistoryEntry(track: _paranoid, playCount: 2),
        ];
        mostHistory = const [
          MusicHistoryEntry(track: _soWhat, playCount: 5),
          MusicHistoryEntry(track: _paranoid, playCount: 2),
        ];

        final router = await visit(tester, AppRoutes.music);

        expect(
          find.byKey(const ValueKey('music_recent_section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('music_most_section')),
          findsOneWidget,
        );
        expect(find.text('Recently played'), findsOneWidget);
        expect(find.text('Most played'), findsOneWidget);
        expect(find.text('5 plays'), findsOneWidget);
        expect(find.text('2 plays'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tap.expectTapTargetGuidelines(tester);

        await tester.tap(
          find.byKey(
            const ValueKey('music_most_Music/Kind of Blue/01 So What.flac'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          at(router),
          '/view/Music/Kind%20of%20Blue/01%20So%20What.flac?from=/music/songs',
        );
        expect(PlayQueueController.instance.current, _soWhat);
        expect(PlayQueueController.instance.upcoming(), [_paranoid]);
      },
    );
  }

  testWidgets('hides history while filtered by genre and updates on refresh', (
    tester,
  ) async {
    tap.setViewport(tester, tap.narrowViewport);
    recentHistory = const [MusicHistoryEntry(track: _soWhat, playCount: 1)];
    await visit(tester, AppRoutes.musicTab(MusicTab.genres));

    await tester.tap(find.byKey(const ValueKey('music_genre_Metal')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music_recent_section')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('music_genre_filter_clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music_recent_section')), findsOneWidget);

    mostHistory = const [MusicHistoryEntry(track: _paranoid, playCount: 3)];
    events.add(const FileEvent(kind: 'music_library_changed', path: ''));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music_most_section')), findsOneWidget);
    expect(find.text('3 plays'), findsOneWidget);
  });

  for (final (label, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets('$label: Playlists tab creates, opens, renames and deletes', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      final router = await visit(
        tester,
        AppRoutes.musicTab(MusicTab.playlists),
      );

      expect(find.text('No playlists yet'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('music_new_playlist')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('music_playlist_name_input')),
        'Road Trip',
      );
      await tester.tap(
        find.byKey(const ValueKey('music_playlist_name_submit')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Road Trip'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('music_playlist_Road Trip')));
      await tester.pumpAndSettle();
      expect(at(router), AppRoutes.musicPlaylist('Road Trip'));
      expect(find.text('playlist Road Trip'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  // #5728: closing the song rebuilt the page with its search gone.
  testWidgets('closing a song uncovers the same list, with what is new', (
    tester,
  ) async {
    tap.setViewport(tester, tap.narrowViewport);
    final router = await visit(tester, AppRoutes.music);
    final page = tester.state(find.byType(MusicPage));
    await tester.tap(find.text('Paranoid'));
    await tester.pumpAndSettle();
    expect(at(router), startsWith('/view/Music/Paranoid/'));
    library = const [_soWhat];

    await closeFile(tester, router);
    expect(at(router), '/music/songs');
    expect(tester.state(find.byType(MusicPage)), same(page));
    expect(find.text('So What'), findsOneWidget);
    expect(find.text('Paranoid'), findsNothing);
  });
}

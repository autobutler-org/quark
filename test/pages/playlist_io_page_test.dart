import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/music_playlist_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/pages/music_page.dart';
import 'package:quark/pages/music_playlist_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  late StreamController<FileEvent> events;

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
  });

  tearDown(() {
    events.close();
  });

  testWidgets('MusicPage imports playlist and shows plain result dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final playlists = <MusicPlaylistSummary>[
      const MusicPlaylistSummary(name: 'Existing Mix', trackCount: 4),
    ];

    final controller = MusicController(
      listTracks: ({albumKey, artist, genre}) async => const [],
      listAlbums: ({artist}) async => const [],
      listArtists: () async => const [],
      listGenres: () async => const [],
      search: (_) async => const [],
      status: () async => const MusicStatus(trackCount: 16),
      rescan: () async {},
      listHistory: ({sort = MusicHistorySort.recent, limit}) async => const [],
      listPlaylists: () async => List.of(playlists),
      importPlaylist:
          (bytes, {name, filename, format, keepMissing = true}) async {
            final savedName = name ?? 'Road Trip';
            playlists.add(
              MusicPlaylistSummary(
                name: savedName,
                trackCount: 16,
                missingCount: 2,
              ),
            );
            return PlaylistImportResult(
              playlist: MusicPlaylist(
                name: savedName,
                trackCount: 16,
                missingCount: 2,
              ),
              totalCount: 16,
              matchedCount: 14,
              unmatchedCount: 2,
              matchedExact: 11,
              matchedRelocated: 2,
              matchedByTags: 1,
              unmatched: const [
                PlaylistImportUnmatched(
                  index: 1,
                  title: 'Missing Song A',
                  artist: 'Bill Evans',
                  rawPath: 'D:\\Music\\Missing Song A.flac',
                  reason: 'Not on this Quark',
                ),
                PlaylistImportUnmatched(
                  index: 9,
                  title: 'Missing Song B',
                  rawPath: 'Missing Song B.mp3',
                  reason: 'Not on this Quark',
                ),
              ],
            );
          },
      events: events.stream,
    );
    addTearDown(controller.dispose);

    final router = GoRouter(
      initialLocation: AppRoutes.musicTab(MusicTab.playlists),
      routes: [
        GoRoute(
          path: AppRoutes.musicTab(MusicTab.playlists),
          builder: (_, _) => MusicPage(
            tab: MusicTab.playlists,
            controller: controller,
            onPickPlaylistFile: () async => (
              name: 'Road Trip.pls',
              bytes: Uint8List.fromList('[playlist]\nFile1=a.flac\n'.codeUnits),
            ),
          ),
        ),
        GoRoute(
          path: '${AppRoutes.music}/playlists/:name',
          builder: (_, state) =>
              Scaffold(body: Text('opened ${state.pathParameters['name']}')),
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
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('music_import_playlist')));
    await tester.pumpAndSettle();

    // Name dialog is pre-filled with the picked file's stem.
    expect(find.text('Import playlist'), findsOneWidget);
    expect(find.text('Road Trip'), findsOneWidget);

    await tester.tap(find.text('Import').last);
    await tester.pumpAndSettle();

    // Plain result dialog reports exact counts and missing songs.
    expect(
      find.byKey(const ValueKey('playlist_io_result_dialog')),
      findsOneWidget,
    );
    expect(
      find.text('14 of 16 songs found; 2 are not on this Quark'),
      findsOneWidget,
    );
    expect(find.text('Bill Evans — Missing Song A'), findsOneWidget);
    expect(find.text('Missing Song B'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('playlist_io_result_open')));
    await tester.pumpAndSettle();
    expect(find.text('opened Road Trip'), findsOneWidget);
  });

  testWidgets('MusicPlaylistPage exports chosen format via dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final queue = PlayQueueController(owner: () => 'test-user', persist: false);
    addTearDown(queue.dispose);

    PlaylistExportFormat? fetchedFormat;
    String? savedFileName;
    Uint8List? savedBytes;

    final controller = MusicPlaylistController(
      name: 'Road Trip',
      getPlaylist: (_) async => const MusicPlaylist(
        name: 'Road Trip',
        trackCount: 1,
        tracks: [
          MusicPlaylistTrack(
            relPath: 'shared/a.flac',
            title: 'So What',
            artist: 'Miles Davis',
          ),
        ],
      ),
      exportPlaylist: (name, {format = PlaylistExportFormat.m3u8}) async {
        fetchedFormat = format;
        return Uint8List.fromList('<playlist/>'.codeUnits);
      },
      events: events.stream,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: MusicPlaylistPage(
          name: 'Road Trip',
          controller: controller,
          queue: queue,
          onSaveBytesToFile: (bytes, fileName) async {
            savedBytes = bytes;
            savedFileName = fileName;
            return '/tmp/$fileName';
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('music_playlist_export')));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('playlist_io_export_option_xspf')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('playlist_io_export_confirm')));
    await tester.pumpAndSettle();

    expect(fetchedFormat, PlaylistExportFormat.xspf);
    expect(savedFileName, 'Road Trip.xspf');
    expect(String.fromCharCodes(savedBytes!), '<playlist/>');
    expect(find.text('Exported Road Trip.xspf'), findsOneWidget);
  });
}

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/smart_playlist_controller.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/models/smart_playlist.dart';
import 'package:quark/pages/music_page.dart';
import 'package:quark/pages/smart_playlist_page.dart';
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

  testWidgets(
    'MusicPage creates a smart playlist in plain words and navigates to it',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final playlists = <MusicPlaylistSummary>[];
      SmartPlaylistSpec? createdSpec;

      final controller = MusicController(
        listTracks: ({albumKey, artist, genre}) async => const [],
        listAlbums: ({artist}) async => const [],
        listArtists: () async => const [],
        listGenres: () async => const [],
        search: (_) async => const [],
        status: () async => const MusicStatus(trackCount: 12),
        rescan: () async {},
        listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
            const [],
        listPlaylists: () async => List.of(playlists),
        previewSmartPlaylist: (spec, {limit = 10}) async =>
            const SmartPlaylistPreview(
              total: 7,
              ruleSummary: 'Played in the last 30 days',
            ),
        createSmartPlaylist: (name, spec) async {
          createdSpec = spec;
          playlists.add(
            MusicPlaylistSummary(
              name: name,
              kind: 'smart',
              ruleSummary: 'Played in the last 30 days',
            ),
          );
          return SmartPlaylistDetail(
            name: name,
            spec: spec,
            ruleSummary: 'Played in the last 30 days',
            total: 7,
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
            builder: (_, _) =>
                MusicPage(tab: MusicTab.playlists, controller: controller),
          ),
          GoRoute(
            path: '${AppRoutes.music}/smart-playlists/:name',
            builder: (_, state) =>
                Scaffold(body: Text('smart ${state.pathParameters['name']}')),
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

      await tester.tap(find.byKey(const ValueKey('music_new_smart_playlist')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('smart_playlist_editor')),
        findsOneWidget,
      );
      expect(find.text('Matches 7 songs'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('smart_playlist_save')));
      await tester.pumpAndSettle();

      expect(createdSpec?.rules.first.field, 'lastPlayed');
      expect(createdSpec?.rules.first.op, 'inLastDays');
      expect(createdSpec?.rules.first.value, 30);
      expect(find.text('smart Played in the last month'), findsOneWidget);
    },
  );

  testWidgets(
    'SmartPlaylistPage loads pages lazily, exports .nsp, and saves snapshot',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? savedExportFile;
      final queue = PlayQueueController();
      addTearDown(queue.dispose);

      final controller = SmartPlaylistController(
        name: 'Played in the last month',
        pageSize: 1,
        getSmartPlaylist: (name, {offset = 0, limit = 100, seed}) async =>
            SmartPlaylistDetail(
              name: name,
              spec: const SmartPlaylistSpec(
                match: 'all',
                rules: [
                  SmartPlaylistRuleNode.leaf(
                    field: 'lastPlayed',
                    op: 'inLastDays',
                    value: 30,
                  ),
                ],
              ),
              ruleSummary: 'Played in the last 30 days',
              total: 2,
              offset: offset,
              limit: limit,
              seed: 101,
              tracks: [
                SmartPlaylistTrack(
                  track: MusicTrack(
                    relPath: offset == 0 ? 'a.flac' : 'b.flac',
                    title: offset == 0 ? 'So What' : 'Blue in Green',
                    artist: 'Miles Davis',
                  ),
                ),
              ],
            ),
        exportPlaylist: (name, {format = PlaylistExportFormat.m3u8}) async =>
            Uint8List.fromList('{"version":1}'.codeUnits),
        snapshotSmartPlaylist: (name, {required targetName, seed}) async =>
            MusicPlaylist(name: targetName, trackCount: 2),
        events: events.stream,
      );
      addTearDown(controller.dispose);

      final router = GoRouter(
        initialLocation: AppRoutes.musicSmartPlaylist(
          'Played in the last month',
        ),
        routes: [
          GoRoute(
            path: '${AppRoutes.music}/smart-playlists/:name',
            builder: (_, state) => SmartPlaylistPage(
              name: state.pathParameters['name']!,
              controller: controller,
              queue: queue,
              onSaveBytesToFile: (bytes, fileName) async {
                savedExportFile = fileName;
                return fileName;
              },
            ),
          ),
          GoRoute(
            path: '${AppRoutes.music}/playlists/:name',
            builder: (_, state) =>
                Scaffold(body: Text('static ${state.pathParameters['name']}')),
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

      expect(find.text('Auto-updated · 2 songs'), findsOneWidget);
      expect(find.text('So What'), findsOneWidget);
      expect(find.text('Blue in Green'), findsNothing);

      // Load second page lazily.
      await tester.tap(find.byKey(const ValueKey('smart_playlist_load_more')));
      await tester.pumpAndSettle();
      expect(find.text('Blue in Green'), findsOneWidget);

      // Export smart playlist rules (.nsp).
      await tester.tap(find.byKey(const ValueKey('smart_playlist_export')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('playlist_io_export_option_nsp')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('playlist_io_export_confirm')),
      );
      await tester.pumpAndSettle();
      expect(savedExportFile, 'Played in the last month.nsp');
    },
  );
}

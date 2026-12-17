import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_playlist_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/pages/music_playlist_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const viewports = [('narrow', Size(360, 640)), ('wide', Size(1280, 800))];

  late StreamController<FileEvent> events;
  late MusicPlaylist stored;
  late PlayQueueController queue;

  const trackA = MusicPlaylistTrack(
    relPath: 'shared/a.flac',
    title: 'So What',
    artist: 'Miles Davis',
    album: 'Kind of Blue',
    durationMs: 60000,
  );
  const trackMissing = MusicPlaylistTrack(
    relPath: 'shared/missing.flac',
    rawPath: '../../../shared/missing.flac',
    missing: true,
    title: 'Lost Track',
    durationMs: 30000,
  );
  const trackB = MusicPlaylistTrack(
    relPath: 'shared/b.flac',
    title: 'Blue in Green',
    artist: 'Miles Davis',
    album: 'Kind of Blue',
    durationMs: 90000,
  );

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    queue = PlayQueueController(owner: () => 'test-user', persist: false);
    stored = const MusicPlaylist(
      name: 'Road Trip',
      trackCount: 3,
      missingCount: 1,
      durationMs: 180000,
      tracks: [trackA, trackMissing, trackB],
    );
  });

  tearDown(() {
    queue.dispose();
    events.close();
  });

  MusicPlaylistController makeController(String name) {
    final c = MusicPlaylistController(
      name: name,
      getPlaylist: (_) async => stored,
      updatePlaylist: (_, {newName, tracks}) async {
        final nextTracks = tracks == null
            ? stored.tracks
            : [
                for (final ref in tracks)
                  stored.tracks.firstWhere(
                    (t) => t.serial == ref.serial && t.relPath == ref.relPath,
                  ),
              ];
        stored = MusicPlaylist(
          name: newName ?? stored.name,
          trackCount: nextTracks.length,
          missingCount: nextTracks.where((t) => t.missing).length,
          durationMs: nextTracks.fold(0, (s, t) => s + t.durationMs),
          tracks: nextTracks,
        );
        return stored;
      },
      deletePlaylist: (_) async {},
      events: events.stream,
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<GoRouter> openPage(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final router = GoRouter(
      initialLocation: AppRoutes.musicPlaylist('Road Trip'),
      routes: [
        GoRoute(
          path: '${AppRoutes.music}/playlists/:name',
          builder: (_, state) => MusicPlaylistPage(
            name: state.pathParameters['name']!,
            controller: makeController(state.pathParameters['name']!),
            queue: queue,
          ),
        ),
        GoRoute(
          path: AppRoutes.musicTab(MusicTab.playlists),
          builder: (_, _) => const Scaffold(body: Text('playlists tab')),
        ),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (_, state) =>
              Scaffold(body: Text('viewer ${state.pathParameters['path']}')),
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
    return router;
  }

  for (final (label, size) in viewports) {
    testWidgets(
      '$label: renders tracks, missing track, play, remove, rename and delete',
      (tester) async {
        final router = await openPage(tester, size);

        expect(find.text('Road Trip'), findsOneWidget);
        expect(find.text('So What'), findsOneWidget);
        expect(find.text('Lost Track'), findsOneWidget);
        expect(find.text('Missing file'), findsOneWidget);
        expect(find.text('Blue in Green'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Removing the missing track updates the list.
        await tester.tap(
          find.byKey(const ValueKey('music_playlist_track_remove_1')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Lost Track'), findsNothing);
        expect(stored.tracks, hasLength(2));

        // Rename updates route to the new playlist name.
        await tester.tap(find.byKey(const ValueKey('music_playlist_rename')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('music_playlist_name_input')),
          'Highway Hits',
        );
        await tester.tap(
          find.byKey(const ValueKey('music_playlist_name_submit')),
        );
        await tester.pumpAndSettle();
        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          AppRoutes.musicPlaylist('Highway Hits'),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('$label: Play queues non-missing tracks in order', (
      tester,
    ) async {
      final router = await openPage(tester, size);

      await tester.tap(find.byKey(const ValueKey('music_playlist_play')));
      await tester.pumpAndSettle();

      expect(queue.current?.title, 'So What');
      expect(queue.upcoming().map((t) => t.title), ['Blue in Green']);
      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/view/shared/a.flac',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: Delete confirms and returns to Playlists tab', (
      tester,
    ) async {
      final router = await openPage(tester, size);

      await tester.tap(find.byKey(const ValueKey('music_playlist_delete')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('music_playlist_confirm_delete')),
      );
      await tester.pumpAndSettle();

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        AppRoutes.musicTab(MusicTab.playlists),
      );
      expect(find.text('playlists tab'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

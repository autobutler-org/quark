import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_playlist_controller.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';

void main() {
  late StreamController<FileEvent> events;
  late MusicPlaylist stored;

  const trackA = MusicPlaylistTrack(
    relPath: 'shared/a.flac',
    title: 'Alpha',
    artist: 'Ann',
    durationMs: 60000,
  );
  const trackMissing = MusicPlaylistTrack(
    relPath: 'shared/gone.flac',
    rawPath: '../../../shared/gone.flac',
    missing: true,
    title: 'Gone',
    durationMs: 45000,
  );
  const trackB = MusicPlaylistTrack(
    relPath: 'shared/b.flac',
    title: 'Beta',
    artist: 'Bo',
    durationMs: 90000,
  );

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    stored = const MusicPlaylist(
      name: 'Road Trip',
      trackCount: 3,
      missingCount: 1,
      durationMs: 195000,
      tracks: [trackA, trackMissing, trackB],
    );
  });

  tearDown(() => events.close());

  MusicPlaylistController build({
    Object? updateFailure,
    Object? deleteFailure,
  }) {
    final c = MusicPlaylistController(
      name: 'Road Trip',
      getPlaylist: (name) async => stored,
      updatePlaylist: (name, {newName, tracks}) async {
        if (updateFailure != null) throw updateFailure;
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
          durationMs: nextTracks.fold(0, (sum, t) => sum + t.durationMs),
          tracks: nextTracks,
        );
        return stored;
      },
      deletePlaylist: (name) async {
        if (deleteFailure != null) throw deleteFailure;
      },
      events: events.stream,
    );
    addTearDown(c.dispose);
    return c;
  }

  test(
    'loads playlist and excludes missing tracks from playableTracks',
    () async {
      final c = build();
      await c.refresh();

      expect(c.tracks, hasLength(3));
      expect(c.playableTracks.map((t) => t.title), ['Alpha', 'Beta']);
      expect(c.error, isNull);
    },
  );

  test(
    'reorders tracks including missing entries and persists order',
    () async {
      final c = build();
      await c.refresh();

      // Drag index 2 (Beta) to index 0.
      final err = await c.reorder(2, 0);
      expect(err, isNull);
      expect(c.tracks.map((t) => t.title), ['Beta', 'Alpha', 'Gone']);

      // Drag index 0 (Beta) to index 1 (after Alpha).
      final err2 = await c.reorder(0, 1);
      expect(err2, isNull);
      expect(c.tracks.map((t) => t.title), ['Alpha', 'Beta', 'Gone']);
    },
  );

  test('rolls back reorder when save fails', () async {
    final c = build(updateFailure: const ApiException(500, 'save'));
    await c.refresh();

    final err = await c.reorder(2, 0);
    expect(err, isA<ApiException>());
    expect(c.tracks.map((t) => t.title), ['Alpha', 'Gone', 'Beta']);
  });

  test('removes a track and rolls back on error', () async {
    final c = build();
    await c.refresh();

    expect(await c.removeAt(1), isNull);
    expect(c.tracks.map((t) => t.title), ['Alpha', 'Beta']);

    final failing = build(updateFailure: const ApiException(500, 'remove'));
    await failing.refresh();
    expect(await failing.removeAt(0), isA<ApiException>());
    expect(failing.tracks.map((t) => t.title), ['Alpha', 'Beta']);
  });

  test('renames and deletes playlist', () async {
    final c = build();
    await c.refresh();

    final renamed = await c.rename('Highway Hits');
    expect(renamed.error, isNull);
    expect(renamed.name, 'Highway Hits');
    expect(c.name, 'Highway Hits');

    expect(await c.delete(), isNull);
  });

  test('refreshes on music_library_changed event', () async {
    final c = build();
    await c.refresh();
    expect(c.tracks, hasLength(3));

    stored = const MusicPlaylist(
      name: 'Road Trip',
      trackCount: 1,
      tracks: [trackA],
    );
    events.add(const FileEvent(kind: 'music_library_changed', path: ''));
    await Future<void>.delayed(Duration.zero);

    expect(c.tracks, hasLength(1));
  });
}

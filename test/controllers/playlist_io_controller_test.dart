import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/music_playlist_controller.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/music/playlist_io_actions.dart';

void main() {
  late StreamController<FileEvent> events;

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
  });

  tearDown(() {
    events.close();
  });

  test(
    'MusicController.importPlaylist forwards bytes and refreshes playlists',
    () async {
      final playlists = <MusicPlaylistSummary>[];
      String? capturedName;
      String? capturedFilename;

      final controller = MusicController(
        listTracks: ({albumKey, artist, genre}) async => const [],
        listAlbums: ({artist}) async => const [],
        listArtists: () async => const [],
        listGenres: () async => const [],
        search: (_) async => const [],
        status: () async => const MusicStatus(trackCount: 16),
        rescan: () async {},
        listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
            const [],
        listPlaylists: () async => List.of(playlists),
        importPlaylist:
            (bytes, {name, filename, format, keepMissing = true}) async {
              capturedName = name;
              capturedFilename = filename;
              playlists.add(
                MusicPlaylistSummary(
                  name: name ?? 'Imported',
                  trackCount: 16,
                  missingCount: 2,
                ),
              );
              return PlaylistImportResult(
                playlist: MusicPlaylist(
                  name: name ?? 'Imported',
                  trackCount: 16,
                  missingCount: 2,
                ),
                totalCount: 16,
                matchedCount: 14,
                unmatchedCount: 2,
                matchedExact: 10,
                matchedRelocated: 3,
                matchedByTags: 1,
                unmatched: const [
                  PlaylistImportUnmatched(
                    index: 4,
                    title: 'Missing One',
                    rawPath: 'D:\\Music\\Missing One.mp3',
                    reason: 'Not on this Quark',
                  ),
                ],
              );
            },
        events: events.stream,
      );
      addTearDown(controller.dispose);

      final outcome = await controller.importPlaylist(
        Uint8List.fromList('#EXTM3U\n'.codeUnits),
        name: 'Road Trip',
        filename: 'Road Trip.m3u8',
      );

      expect(outcome.error, isNull);
      expect(capturedName, 'Road Trip');
      expect(capturedFilename, 'Road Trip.m3u8');
      expect(outcome.result?.matchedCount, 14);
      expect(outcome.result?.unmatchedCount, 2);
      expect(
        outcome.result?.toPackageSummary().summaryLine,
        '14 of 16 songs found; 2 are not on this Quark',
      );
      expect(controller.playlists.map((p) => p.name), ['Road Trip']);
    },
  );

  test(
    'MusicController.importPlaylist returns error without throwing',
    () async {
      final controller = MusicController(
        listTracks: ({albumKey, artist, genre}) async => const [],
        listAlbums: ({artist}) async => const [],
        listArtists: () async => const [],
        listGenres: () async => const [],
        search: (_) async => const [],
        status: () async => const MusicStatus(trackCount: 0),
        rescan: () async {},
        listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
            const [],
        listPlaylists: () async => const [],
        importPlaylist:
            (bytes, {name, filename, format, keepMissing = true}) async =>
                throw ApiException(413, 'import playlist'),
        events: events.stream,
      );
      addTearDown(controller.dispose);

      final outcome = await controller.importPlaylist(Uint8List(0));
      expect(outcome.result, isNull);
      expect(Errors.playlistImport(outcome.error), Errors.playlistTooLarge);
    },
  );

  test(
    'MusicPlaylistController.export passes playlist name and format',
    () async {
      String? exportedName;
      PlaylistExportFormat? exportedFormat;

      final controller = MusicPlaylistController(
        name: 'Road Trip',
        getPlaylist: (name) async => MusicPlaylist(name: name),
        exportPlaylist: (name, {format = PlaylistExportFormat.m3u8}) async {
          exportedName = name;
          exportedFormat = format;
          return Uint8List.fromList('[playlist]\n'.codeUnits);
        },
        events: events.stream,
      );
      addTearDown(controller.dispose);

      final bytes = await controller.export(format: PlaylistExportFormat.pls);
      expect(exportedName, 'Road Trip');
      expect(exportedFormat, PlaylistExportFormat.pls);
      expect(String.fromCharCodes(bytes), '[playlist]\n');
    },
  );

  test('Errors helpers and defaultImportedPlaylistName stay plain', () {
    expect(
      Errors.playlistImport(ApiException(409, 'import')),
      Errors.playlistNameTaken,
    );
    expect(
      Errors.playlistImport(ApiException(413, 'import')),
      Errors.playlistTooLarge,
    );
    expect(
      Errors.playlistImport(ApiException(400, 'import')),
      Errors.playlistImportInvalid,
    );
    expect(
      Errors.playlistExport(ApiException(413, 'export')),
      Errors.playlistTooLarge,
    );
    expect(
      defaultImportedPlaylistName(r'C:\Users\Alice\Road Trip.xspf'),
      'Road Trip',
    );
    expect(defaultImportedPlaylistName('.m3u8'), '.m3u8');
  });
}

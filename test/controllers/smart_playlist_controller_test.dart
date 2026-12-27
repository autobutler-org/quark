import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/smart_playlist_controller.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/models/smart_playlist.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  late StreamController<FileEvent> events;

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
  });

  tearDown(() {
    events.close();
  });

  test(
    'SmartPlaylistController paginates lazily and reuses random seed',
    () async {
      final calls = <({int offset, int limit, int? seed})>[];
      final controller = SmartPlaylistController(
        name: 'Played in the last month',
        pageSize: 2,
        getSmartPlaylist: (name, {offset = 0, limit = 100, seed}) async {
          calls.add((offset: offset, limit: limit, seed: seed));
          if (offset == 0) {
            return const SmartPlaylistDetail(
              name: 'Played in the last month',
              spec: SmartPlaylistSpec(match: 'all'),
              ruleSummary: 'Played in the last 30 days',
              total: 3,
              offset: 0,
              limit: 2,
              seed: 98765,
              tracks: [
                SmartPlaylistTrack(
                  track: MusicTrack(relPath: 'a.flac', title: 'Alpha'),
                  playCount: 4,
                  rating: 5,
                  loved: true,
                ),
                SmartPlaylistTrack(
                  track: MusicTrack(relPath: 'b.flac', title: 'Beta'),
                  playCount: 2,
                ),
              ],
            );
          }
          return const SmartPlaylistDetail(
            name: 'Played in the last month',
            spec: SmartPlaylistSpec(match: 'all'),
            ruleSummary: 'Played in the last 30 days',
            total: 3,
            offset: 2,
            limit: 2,
            seed: 98765,
            tracks: [
              SmartPlaylistTrack(
                track: MusicTrack(relPath: 'c.flac', title: 'Gamma'),
              ),
            ],
          );
        },
        events: events.stream,
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      expect(controller.tracks.map((t) => t.track.title), ['Alpha', 'Beta']);
      expect(controller.total, 3);
      expect(controller.hasMore, isTrue);

      await controller.loadMore();
      expect(controller.tracks.map((t) => t.track.title), [
        'Alpha',
        'Beta',
        'Gamma',
      ]);
      expect(controller.hasMore, isFalse);
      expect(calls[1].offset, 2);
      expect(calls[1].seed, 98765);

      // #5728: a refresh keeps what was loaded, in the order it was in.
      await controller.refresh();
      expect(controller.tracks.map((t) => t.track.title), [
        'Alpha',
        'Beta',
        'Gamma',
      ]);
      expect(calls[2], (offset: 0, limit: 2, seed: 98765));
      expect(calls[3].offset, 2);
    },
  );

  test(
    'SmartPlaylistController updates, snapshots, exports, and deletes',
    () async {
      PlaylistExportFormat? exportedFormat;
      String? snapshotTarget;
      String? deletedName;

      final controller = SmartPlaylistController(
        name: 'Jazz Mix',
        getSmartPlaylist: (name, {offset = 0, limit = 100, seed}) async =>
            SmartPlaylistDetail(
              name: name,
              spec: const SmartPlaylistSpec(match: 'all'),
              ruleSummary: 'Genre is Jazz',
              total: 1,
              seed: 12,
              tracks: const [
                SmartPlaylistTrack(
                  track: MusicTrack(relPath: 'jazz.flac', title: 'So What'),
                ),
              ],
            ),
        updateSmartPlaylist: (name, {newName, spec}) async =>
            SmartPlaylistDetail(
              name: newName ?? name,
              spec: spec ?? const SmartPlaylistSpec(match: 'all'),
              ruleSummary: 'Genre is Soul',
              total: 1,
              seed: 12,
            ),
        snapshotSmartPlaylist: (name, {required targetName, seed}) async {
          snapshotTarget = targetName;
          return MusicPlaylist(name: targetName, trackCount: 1);
        },
        exportPlaylist: (name, {format = PlaylistExportFormat.m3u8}) async {
          exportedFormat = format;
          return Uint8List.fromList('{"version":1}'.codeUnits);
        },
        deleteSmartPlaylist: (name) async {
          deletedName = name;
        },
        events: events.stream,
      );
      addTearDown(controller.dispose);

      await controller.refresh();

      final updated = await controller.update(
        newName: 'Soul Mix',
        spec: SmartPlaylistSpec.fromDraft(defaultSmartPlaylistPresets[1].draft),
      );
      expect(updated.error, isNull);
      expect(updated.name, 'Soul Mix');
      expect(controller.name, 'Soul Mix');

      final snap = await controller.saveSnapshot('Soul Mix Copy');
      expect(snap.error, isNull);
      expect(snapshotTarget, 'Soul Mix Copy');

      final raw = await controller.export(format: PlaylistExportFormat.nsp);
      expect(exportedFormat, PlaylistExportFormat.nsp);
      expect(raw, isNotEmpty);

      final delErr = await controller.delete();
      expect(delErr, isNull);
      expect(deletedName, 'Soul Mix');
    },
  );

  test('SmartPlaylistSpec round-trips through SmartPlaylistDraft cleanly', () {
    final preset = defaultSmartPlaylistPresets[3].draft; // Forgotten favorites
    final spec = SmartPlaylistSpec.fromDraft(preset);
    expect(spec.match, 'all');
    expect(spec.rules.length, 2);
    expect(spec.rules[0].field, 'rating');
    expect(spec.rules[0].op, 'gte');
    expect(spec.rules[0].value, 4);
    expect(spec.rules[1].field, 'lastPlayed');
    expect(spec.rules[1].op, 'notInLastDays');
    expect(spec.rules[1].value, 90);

    final restored = spec.toDraft(name: preset.name);
    expect(restored.name, 'Forgotten favorites');
    expect(restored.rules.length, 2);
    expect(restored.rules[0].field, SmartPlaylistField.rating);
    expect(restored.rules[0].value, '4');
    expect(restored.rules[1].field, SmartPlaylistField.lastPlayed);
    expect(restored.rules[1].op, SmartPlaylistOperator.notInLastDays);
    expect(restored.rules[1].value, '90');
  });

  test('Errors.smartPlaylist maps status codes to plain English', () {
    expect(
      Errors.smartPlaylist(ApiException(409), 'create the smart playlist'),
      Errors.playlistNameTaken,
    );
    expect(
      Errors.smartPlaylist(ApiException(400), 'create the smart playlist'),
      Errors.smartPlaylistInvalidRules,
    );
    expect(
      Errors.smartPlaylist(ApiException(413), 'create the smart playlist'),
      Errors.smartPlaylistTooLarge,
    );
    expect(
      Errors.smartPlaylist(ApiException(500), 'create the smart playlist'),
      isNotEmpty,
    );
  });
}

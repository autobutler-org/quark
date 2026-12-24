import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_queue_sheet_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Unit tests for [MusicQueueSheetController] using injectable callbacks and
/// verifying error copy comes from [Errors].
void main() {
  MusicTrack track(String name) =>
      MusicTrack(relPath: 'Music/$name.mp3', title: name);

  late PlayQueueController queue;

  setUp(() {
    queue = PlayQueueController(
      owner: () => 'quark.test\nann',
      random: Random(7),
      persist: false,
    );
  });

  test(
    'saveAsPlaylist refuses blank name and empty queue with Errors copy',
    () async {
      final controller = MusicQueueSheetController(
        queue: queue,
        createPlaylist: (_, {tracks}) async =>
            throw StateError('should not call network'),
      );
      addTearDown(controller.dispose);

      final blank = await controller.saveAsPlaylist('   ');
      expect(blank.saved, isFalse);
      expect(blank.error, Errors.nameBlank);

      final empty = await controller.saveAsPlaylist('My Mix');
      expect(empty.saved, isFalse);
      expect(empty.error, Errors.musicQueueEmptyToSave);
      expect(controller.error, Errors.musicQueueEmptyToSave);
    },
  );

  test('saveAsPlaylist caps at 2000 tracks and reports truncation', () async {
    final big = [for (var i = 0; i < 2050; i++) track('S$i')];
    queue.playFrom(big, big.first, startIndex: 0);

    List<MusicPlaylistTrackRef>? sent;
    final controller = MusicQueueSheetController(
      queue: queue,
      createPlaylist: (name, {tracks}) async {
        sent = tracks;
        return MusicPlaylist(name: name, tracks: const []);
      },
    );
    addTearDown(controller.dispose);

    final result = await controller.saveAsPlaylist('Big Mix');
    expect(result.saved, isTrue);
    expect(result.truncated, isTrue);
    expect(result.error, isNull);
    expect(sent?.length, PlayQueueController.maxSavedPlaylistTracks);
  });

  test(
    'saveAsPlaylist maps 409, 400, and generic failures via Errors',
    () async {
      queue.playOne(track('A'));

      for (final (err, expected) in [
        (ApiException(409, 'create playlist'), Errors.playlistNameTaken),
        (ApiException(400, 'create playlist'), Errors.playlistNameInvalid),
        (Exception('boom'), Errors.couldNot('save the queue as a playlist')),
      ]) {
        final controller = MusicQueueSheetController(
          queue: queue,
          createPlaylist: (_, {tracks}) async => throw err,
        );
        final result = await controller.saveAsPlaylist('Mix');
        expect(result.saved, isFalse);
        expect(result.error, expected);
        expect(controller.error, expected);
        controller.dispose();
      }
    },
  );

  test(
    'setShuffleMode loads play history for fewerRepeats and tolerates offline failure',
    () async {
      final tracks = [for (var i = 0; i < 20; i++) track('T$i')];
      queue.playFrom(tracks, tracks.first, startIndex: 0);

      var fetched = 0;
      final controller = MusicQueueSheetController(
        queue: queue,
        listHistory: ({sort = MusicHistorySort.recent, limit}) async {
          fetched++;
          return [
            MusicHistoryEntry(
              track: tracks[1],
              playCount: 5,
              lastPlayedAt: DateTime.now().subtract(
                const Duration(minutes: 10),
              ),
            ),
          ];
        },
      );
      addTearDown(controller.dispose);

      await controller.setShuffleMode(MusicQueueShuffleMode.fewerRepeats);
      expect(fetched, 1);
      expect(queue.shuffleMode, MusicQueueShuffleMode.fewerRepeats);
      expect(controller.isLoadingHistory, isFalse);
      expect(controller.error, isNull);

      // Offline failure keeps shuffle mode active without setting an error.
      final offlineController = MusicQueueSheetController(
        queue: queue,
        listHistory: ({sort = MusicHistorySort.recent, limit}) async {
          throw Exception('offline');
        },
      );
      addTearDown(offlineController.dispose);

      await offlineController.setShuffleMode(
        MusicQueueShuffleMode.fewerRepeats,
      );
      expect(queue.shuffleMode, MusicQueueShuffleMode.fewerRepeats);
      expect(offlineController.isLoadingHistory, isFalse);
      expect(offlineController.error, isNull);
    },
  );
}

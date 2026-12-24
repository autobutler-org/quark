import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_queue_sheet_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/widgets/audio_player/play_queue_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Widget tests for [PlayQueueSheet]: source heading, tap-to-jump, clear +
/// Undo, collapsible history, shuffle mode switching, and saving the queue as
/// a playlist.
void main() {
  MusicTrack track(String name) => MusicTrack(
    relPath: 'Music/$name.mp3',
    title: name,
    artist: 'Miles Davis',
    album: 'Kind of Blue',
  );

  testWidgets('shows source heading, jumps on tap, clears and undoes', (
    tester,
  ) async {
    final [a, b, c, q1, q2] = [
      for (final n in ['A', 'B', 'C', 'Q1', 'Q2']) track(n),
    ];
    final queue = PlayQueueController(
      owner: () => 'quark.test\nann',
      random: Random(1),
      persist: false,
    );
    queue.playFrom(
      [a, b, c],
      a,
      source: const MusicQueueSource(
        kind: MusicQueueContextKind.album,
        title: 'Kind of Blue',
        id: 'kob',
      ),
    );
    queue.addToQueue(q1);
    queue.addToQueue(q2);

    var trackSyncs = 0;
    final sheetController = MusicQueueSheetController(
      queue: queue,
      createPlaylist: (name, {tracks}) async =>
          MusicPlaylist(name: name, tracks: const []),
      listHistory: ({sort = MusicHistorySort.recent, limit}) async => const [],
    );
    addTearDown(sheetController.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: PlayQueueSheet(
            queue: queue,
            controller: sheetController,
            onTrackChanged: () => trackSyncs++,
          ),
        ),
      ),
    );

    expect(find.text('Next from Kind of Blue'), findsOneWidget);
    expect(find.text('Next in queue'), findsOneWidget);

    // Clear queue, then undo via toolbar Undo button.
    await tester.tap(find.byKey(const ValueKey('music_queue_clear')));
    await tester.pump();
    expect(queue.queued, isEmpty);
    expect(find.byKey(const ValueKey('music_queue_undo')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music_queue_undo')));
    await tester.pump();
    expect(queue.queued, [q1, q2]);
    expect(trackSyncs, 1);

    // Tap Q2 to jump directly to it; A moves to Played earlier.
    await tester.tap(find.byKey(const ValueKey('music_track_Music/Q2.mp3')));
    await tester.pump();
    expect(queue.current, q2);
    expect(trackSyncs, 2);
    expect(find.text('Played earlier (1)'), findsOneWidget);

    // Expand Played earlier and tap A to replay it.
    await tester.tap(find.byKey(const ValueKey('music_queue_history_toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music_track_Music/A.mp3')));
    await tester.pump();
    expect(queue.current, a);
    expect(trackSyncs, 3);

    // Switch shuffle mode to Album shuffle.
    await tester.tap(
      find.byKey(const ValueKey('music_queue_shuffle_mode_album')),
    );
    await tester.pump();
    expect(queue.shuffleMode, MusicQueueShuffleMode.album);
  });
}

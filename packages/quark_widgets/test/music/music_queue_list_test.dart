import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The play queue list (#2983, #3000): its sections, source heading,
/// collapsible history (honoring reduced motion), reorder/jump/promote/remove
/// callbacks, play-order shuffle selector, Undo, Save as playlist, and error
/// banner across narrow and wide viewports.
void main() {
  MusicTrackItem item(String name) =>
      MusicTrackItem(path: '$name.flac', title: name, artist: 'Artist');

  testBothViewports('lists now playing, queued and upcoming tracks', (
    tester,
    size,
  ) async {
    final removed = <int>[];
    var cleared = 0;
    await pumpAt(
      tester,
      MusicQueueList(
        nowPlaying: MusicTrackItem(
          path: 'long.flac',
          title: 'A title that keeps going ' * 20,
          artist: 'An artist with a long name ' * 10,
        ),
        queued: [item('Queued A'), item('Queued B')],
        upcoming: [item('Upcoming')],
        coverBuilder: (context, track) => Text('cover ${track.title}'),
        onRemoveQueued: removed.add,
        onClearQueue: () => cleared++,
      ),
      size: size,
    );

    expect(find.text('Now playing'), findsOneWidget);
    expect(find.text('Next in queue'), findsOneWidget);
    expect(find.text('Next up'), findsOneWidget);
    expect(find.byKey(const ValueKey('music_queue_now_playing')), findsOne);
    expect(find.byKey(const ValueKey('music_queue_queued_1')), findsOne);
    expect(find.byKey(const ValueKey('music_queue_upcoming_0')), findsOne);
    expect(find.text('cover Upcoming'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('music_queue_remove_1')));
    await tester.tap(find.byKey(const ValueKey('music_queue_clear')));

    expect(removed, [1]);
    expect(cleared, 1);
  });

  testBothViewports('says when there is nothing else to play', (
    tester,
    size,
  ) async {
    await pumpAt(tester, MusicQueueList(nowPlaying: item('Only')), size: size);

    expect(find.text('Nothing else to play.'), findsOneWidget);
    expect(find.text('Next in queue'), findsNothing);
    expect(find.text('Next up'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides remove and clear without their callbacks', (tester) async {
    await pumpAt(tester, MusicQueueList(queued: [item('Queued')]));

    expect(find.byKey(const ValueKey('music_queue_remove_0')), findsNothing);
    expect(find.byKey(const ValueKey('music_queue_clear')), findsNothing);
    expect(find.text('Now playing'), findsNothing);
  });

  testBothViewports('renders source heading, toolbar, history, and actions', (
    tester,
    size,
  ) async {
    final tappedHistory = <int>[];
    final tappedQueued = <int>[];
    final tappedUpcoming = <int>[];
    final promoted = <int>[];
    final removedUpcoming = <int>[];
    final reordered = <(int, int)>[];
    final modes = <MusicQueueShuffleMode>[];
    var historyToggled = 0;
    var reshuffled = 0;
    var undone = 0;
    var saved = 0;

    await pumpAt(
      tester,
      MusicQueueList(
        sourceTitle: 'Kind of Blue',
        history: [item('Earlier')],
        showHistory: true,
        nowPlaying: item('Now'),
        queued: [item('Q1'), item('Q2')],
        upcoming: [item('U1'), item('U2')],
        shuffleMode: MusicQueueShuffleMode.trueShuffle,
        canUndo: true,
        error: "Couldn't save the queue as a playlist.",
        onToggleHistory: () => historyToggled++,
        onTapHistory: tappedHistory.add,
        onTapQueued: tappedQueued.add,
        onReorderQueued: (from, to) => reordered.add((from, to)),
        onRemoveQueued: (_) {},
        onClearQueue: () {},
        onTapUpcoming: tappedUpcoming.add,
        onPromoteUpcoming: promoted.add,
        onRemoveUpcoming: removedUpcoming.add,
        onShuffleModeChanged: modes.add,
        onReshuffle: () => reshuffled++,
        onUndo: () => undone++,
        onSaveAsPlaylist: () => saved++,
      ),
      size: size,
    );

    expect(find.text('Played earlier (1)'), findsOneWidget);
    expect(find.byKey(const ValueKey('music_queue_history_0')), findsOneWidget);
    expect(find.byKey(const ValueKey('music_queue_error')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(
      find.byKey(const ValueKey('music_queue_shuffle_mode_album')),
    );
    await tester.tap(find.byKey(const ValueKey('music_queue_reshuffle')));
    await tester.tap(find.byKey(const ValueKey('music_queue_undo')));
    await tester.tap(find.byKey(const ValueKey('music_queue_save_playlist')));
    await tester.tap(find.byKey(const ValueKey('music_queue_history_toggle')));
    await tester.tap(find.byKey(const ValueKey('music_track_Earlier.flac')));

    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('music_queue_drag_0')),
      120,
      scrollable: scrollable,
    );
    expect(find.byKey(const ValueKey('music_queue_drag_0')), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('music_track_Q2.flac')),
      120,
      scrollable: scrollable,
    );
    await tester.tap(find.byKey(const ValueKey('music_track_Q2.flac')));

    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    list.onReorderItem!(1, 0);

    await tester.scrollUntilVisible(
      find.text('Next from Kind of Blue'),
      120,
      scrollable: scrollable,
    );
    expect(find.text('Next from Kind of Blue'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('music_queue_remove_upcoming_1')),
      120,
      scrollable: scrollable,
    );
    await tester.tap(find.byKey(const ValueKey('music_queue_promote_0')));
    await tester.tap(
      find.byKey(const ValueKey('music_queue_remove_upcoming_1')),
    );
    await tester.tap(find.byKey(const ValueKey('music_track_U1.flac')));

    expect(modes, [MusicQueueShuffleMode.album]);
    expect(reshuffled, 1);
    expect(undone, 1);
    expect(saved, 1);
    expect(historyToggled, 1);
    expect(tappedHistory, [0]);
    expect(tappedQueued, [1]);
    expect(reordered, [(1, 0)]);
    expect(promoted, [0]);
    expect(removedUpcoming, [1]);
    expect(tappedUpcoming, [0]);
  });

  testWidgets('honors reduced motion when expanding history and saving', (
    tester,
  ) async {
    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MusicQueueList(
          history: [item('Earlier')],
          showHistory: true,
          nowPlaying: item('Now'),
          savingPlaylist: true,
          onToggleHistory: () {},
          onSaveAsPlaylist: () {},
        ),
      ),
    );

    final crossFade = tester.widget<AnimatedCrossFade>(
      find.byType(AnimatedCrossFade),
    );
    expect(crossFade.duration, Duration.zero);
    expect(find.byType(QuarkLoader), findsOneWidget);
    final saveButton = tester.widget<TextButton>(
      find.byKey(const ValueKey('music_queue_save_playlist')),
    );
    expect(saveButton.onPressed, isNull);
  });
}

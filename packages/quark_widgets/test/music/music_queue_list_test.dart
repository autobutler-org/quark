import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The play queue list: its three sections, its empty state, and the remove
/// and clear callbacks.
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
}

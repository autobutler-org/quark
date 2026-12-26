import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/widgets/layout/music_player_bar_host.dart';

import '../../support/pump.dart';

/// #4764: the mini player bar sits under every page while something is
/// queued, out of the full player's way, and the pages keep their state as
/// it comes and goes.
void main() {
  const one = MusicTrack(relPath: 'Music/one.mp3', title: 'One', artist: 'Ann');
  const two = MusicTrack(relPath: 'Music/two.mp3', title: 'Two');
  late PlayQueueController queue;
  late MusicPlayerController player;
  late List<MusicTrack> opened;

  setUp(() {
    queue = PlayQueueController(owner: () => 'ann');
    player = MusicPlayerController(queue: queue);
    opened = [];
  });

  tearDown(() => player.dispose());

  Future<void> pumpHost(WidgetTester tester, {Size size = narrowViewport}) =>
      pumpApp(
        tester,
        const _Counter(),
        size: size,
        brightness: Brightness.light,
        scaffold: true,
        builder: (context, child) => MusicPlayerBarHost(
          player: player,
          onOpen: opened.add,
          child: child!,
        ),
      );

  final bar = find.byKey(const ValueKey('music_player_bar'));

  testWidgets('shows nothing until something is queued', (tester) async {
    await pumpHost(tester);

    expect(bar, findsNothing);
  });

  testBothViewports('shows the track, and opens the full player on it', (
    tester,
    size,
  ) async {
    queue.playFrom([one, two], one);
    await pumpHost(tester, size: size);

    expect(bar, findsOneWidget);
    expect(find.text('One'), findsOneWidget);
    expect(find.text('Ann'), findsOneWidget);
    final next = tester.widget<IconButton>(
      find.byKey(const ValueKey('music_mini_player_next')),
    );
    expect(next.onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('music_mini_player')));
    expect(opened, [one]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the page keeps its state as the bar comes and goes', (
    tester,
  ) async {
    await pumpHost(tester);
    await tester.tap(find.text('0'));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    queue.playFrom([one], one);
    await tester.pump();
    expect(bar, findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    await player.close();
    await tester.pump();
    expect(bar, findsNothing);
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('stays out of the full player\'s way', (tester) async {
    queue.playFrom([one], one);
    await pumpHost(tester);

    player.openView();
    await tester.pump();
    expect(bar, findsNothing);

    player.closeView();
    await tester.pump();
    expect(bar, findsOneWidget);
  });

  testWidgets('stays out of the keyboard\'s way', (tester) async {
    queue.playFrom([one], one);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await pumpHost(tester);

    expect(bar, findsNothing);
  });
}

/// A page with state of its own: a count that goes up when tapped.
class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _count = 0;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => setState(() => _count++),
    child: Text('$_count'),
  );
}

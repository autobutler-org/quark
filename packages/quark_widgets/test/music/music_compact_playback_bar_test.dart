import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The compact anchored playback bar shown below full-height lyrics on phones:
/// layout at both viewports, tap-target guidelines, and transport callbacks.
void main() {
  testBothViewports('renders times, scrubber, and transport controls', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Center(
        child: MusicCompactPlaybackBar(
          position: const Duration(minutes: 1, seconds: 5),
          duration: const Duration(minutes: 3, seconds: 40),
          isPlaying: true,
          onTogglePlay: () {},
          onSeek: (_) {},
          onPrevious: () {},
          onNext: () {},
        ),
      ),
      size: size,
    );

    expect(find.text('1:05'), findsOneWidget);
    expect(find.text('3:40'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music_compact_scrubber')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('music_compact_play')), findsOneWidget);
    expect(find.byKey(const ValueKey('music_queue_previous')), findsOneWidget);
    expect(find.byKey(const ValueKey('music_queue_next')), findsOneWidget);
    expect(find.byTooltip('Pause (Space)'), findsOneWidget);
    expect(find.byTooltip('Previous (Shift+←)'), findsOneWidget);
    expect(find.byTooltip('Next (Shift+→)'), findsOneWidget);
    await expectTapTargetGuidelines(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dispatches play/pause, previous, next, and seek callbacks', (
    tester,
  ) async {
    var toggled = 0;
    var previous = 0;
    var next = 0;
    final seeks = <Duration>[];

    await pumpAt(
      tester,
      MusicCompactPlaybackBar(
        position: Duration.zero,
        duration: const Duration(seconds: 100),
        isPlaying: false,
        onTogglePlay: () => toggled++,
        onPrevious: () => previous++,
        onNext: () => next++,
        onSeek: seeks.add,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('music_compact_play')));
    await tester.tap(find.byKey(const ValueKey('music_queue_previous')));
    await tester.tap(find.byKey(const ValueKey('music_queue_next')));
    await tester.tap(find.byKey(const ValueKey('music_compact_scrubber')));

    expect(toggled, 1);
    expect(previous, 1);
    expect(next, 1);
    expect(seeks, isNotEmpty);
  });

  testWidgets('a screen reader hears the time played', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(
      tester,
      MusicCompactPlaybackBar(
        position: const Duration(minutes: 1),
        duration: const Duration(minutes: 4),
        isPlaying: true,
        onTogglePlay: () {},
        onSeek: (_) {},
      ),
    );

    expect(find.semantics.byValue('Playback position 1:00'), findsOne);
    semantics.dispose();
  });
}

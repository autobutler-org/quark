import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The mini player bar (#4764): each press calls back, a null callback
/// disables or hides its button, and loading, error and progress show.
void main() {
  Widget bar({
    bool isPlaying = false,
    bool isLoading = false,
    String? error,
    double progress = 0.25,
    List<String>? pressed,
    bool withNext = true,
    bool withClose = true,
  }) => Align(
    alignment: Alignment.bottomCenter,
    child: MusicMiniPlayer(
      title: 'So What, from the 1959 sessions, in a title long enough to wrap',
      subtitle: 'Miles Davis',
      isPlaying: isPlaying,
      isLoading: isLoading,
      error: error,
      progress: progress,
      onPlayPause: () => pressed?.add('play'),
      onNext: withNext ? () => pressed?.add('next') : null,
      onOpen: () => pressed?.add('open'),
      onClose: withClose ? () => pressed?.add('close') : null,
    ),
  );

  testBothViewports('reports each press and fits the viewport', (
    tester,
    size,
  ) async {
    final pressed = <String>[];
    await pumpAt(tester, bar(pressed: pressed), size: size);

    for (final key in [
      'music_mini_player_play',
      'music_mini_player_next',
      'music_mini_player',
      'music_mini_player_close',
    ]) {
      await tester.tap(find.byKey(ValueKey(key)));
    }

    expect(pressed, ['play', 'next', 'open', 'close']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('play turns to pause while playing', (tester) async {
    await pumpAt(tester, bar(isPlaying: true));

    expect(find.byIcon(QuarkIcons.pause), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
  });

  testWidgets('a null next disables it, and a null close hides it', (
    tester,
  ) async {
    await pumpAt(tester, bar(withNext: false, withClose: false));

    final next = tester.widget<IconButton>(
      find.byKey(const ValueKey('music_mini_player_next')),
    );
    expect(next.onPressed, isNull);
    expect(find.byKey(const ValueKey('music_mini_player_close')), findsNothing);
  });

  testWidgets('loading shows a loader for the play button', (tester) async {
    await pumpAt(tester, bar(isLoading: true));

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('music_mini_player_play')), findsNothing);
  });

  testWidgets('an error takes the subtitle\'s place', (tester) async {
    await pumpAt(tester, bar(error: 'This file could not be played.'));

    expect(find.text('This file could not be played.'), findsOneWidget);
    expect(find.text('Miles Davis'), findsNothing);
  });

  testBothViewports('with a speed and an error, everything still fits and is '
      'named', (tester, size) async {
    final semantics = tester.ensureSemantics();
    var speeds = 0;
    await pumpAt(
      tester,
      MusicMiniPlayer(
        title: 'Someone with a long name',
        error: 'Skipped 12 messages',
        isPlaying: true,
        coverBuilder: (_) => const SizedBox(),
        coverLabel: 'Voice message',
        openLabel: 'Go to message',
        speed: 1.5,
        onSpeed: () => speeds++,
        onPlayPause: () {},
        onNext: () {},
        onOpen: () {},
        onClose: () {},
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('1.5×'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Go to message')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Cover for')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('music_mini_player_speed')));
    expect(speeds, 1);
    semantics.dispose();
  });

  testWidgets('shows progress, held between 0 and 1', (tester) async {
    await pumpAt(tester, bar(progress: 1.5));

    final indicator = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(indicator.value, 1.0);
  });

  testWidgets('under reduced motion, still shows the loader', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await pumpAt(tester, bar(isLoading: true));
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/widgets/audio_player/audio_controls.dart';

import '../../support/fake_music_engine.dart';

/// The transport buttons were bare icons, so a screen reader said only
/// "button" and hovering one said nothing.
void main() {
  Future<FakeMusicEngine> pumpControls(
    WidgetTester tester, {
    required bool playing,
    required bool muted,
  }) async {
    final engine = FakeMusicEngine()
      ..value = MusicEngineState(
        position: const Duration(seconds: 30),
        duration: const Duration(minutes: 2),
        playing: playing,
      );
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AudioControls(
              controller: engine,
              muted: muted,
              onToggleMute: () {},
              volume: 0.6,
              onVolume: (_) {},
              onTogglePlay: () {},
              speed: 1,
              speeds: const [1, 2],
              onSpeed: (_) {},
            ),
          ),
        ),
      ),
    );
    return engine;
  }

  testWidgets('every button has a name', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpControls(tester, playing: false, muted: false);

    for (final name in const [
      'Back 10 seconds (←)',
      'Play (Space)',
      'Forward 10 seconds (→)',
      'Mute (M)',
    ]) {
      expect(find.byTooltip(name), findsOneWidget, reason: name);
    }
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('play and mute are named for what they do next', (tester) async {
    await pumpControls(tester, playing: true, muted: true);

    expect(find.byTooltip('Pause (Space)'), findsOneWidget);
    expect(find.byTooltip('Play (Space)'), findsNothing);
    expect(find.byTooltip('Unmute (M)'), findsOneWidget);
    expect(find.byTooltip('Mute (M)'), findsNothing);
  });

  testWidgets('the named seek buttons move ten seconds each way', (
    tester,
  ) async {
    final engine = await pumpControls(tester, playing: false, muted: false);

    await tester.tap(find.byTooltip('Back 10 seconds (←)'));
    await tester.tap(find.byTooltip('Forward 10 seconds (→)'));

    expect(engine.seeks.first, const Duration(seconds: 20));
    expect(engine.seeks, hasLength(2));
  });

  testWidgets('the scrubber reads the time played', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpControls(tester, playing: true, muted: false);

    expect(find.semantics.byValue('Playback position 0:30'), findsOne);
    semantics.dispose();
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const play = ValueKey('photo_clip_play');
  const mute = ValueKey('photo_clip_mute');

  testWidgets('a tap on each button calls its callback', (tester) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      Center(
        child: PhotoClipControls(
          playing: false,
          muted: false,
          onPlayToggle: () => calls.add('play'),
          onMuteToggle: () => calls.add('mute'),
        ),
      ),
    );

    await tester.tap(find.byKey(play));
    await tester.tap(find.byKey(mute));

    expect(calls, ['play', 'mute']);
  });

  testWidgets('names what a tap will do, stopped with sound', (tester) async {
    await pumpAt(
      tester,
      Center(
        child: PhotoClipControls(
          playing: false,
          muted: false,
          onPlayToggle: () {},
          onMuteToggle: () {},
        ),
      ),
    );

    expect(find.byTooltip('Play clip'), findsOneWidget);
    expect(find.byTooltip('Mute'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.play_arrow), findsOneWidget);
    expect(find.byIcon(QuarkIcons.volume_up), findsOneWidget);
  });

  testWidgets('names what a tap will do, playing muted', (tester) async {
    await pumpAt(
      tester,
      Center(
        child: PhotoClipControls(
          playing: true,
          muted: true,
          onPlayToggle: () {},
          onMuteToggle: () {},
        ),
      ),
    );

    expect(find.byTooltip('Stop clip'), findsOneWidget);
    expect(find.byTooltip('Unmute'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.pause), findsOneWidget);
    expect(find.byIcon(QuarkIcons.volume_off), findsOneWidget);
  });

  testWidgets('play is disabled while the clip loads, mute is not', (
    tester,
  ) async {
    var muted = 0;
    await pumpAt(
      tester,
      Center(
        child: PhotoClipControls(
          playing: false,
          muted: false,
          onPlayToggle: null,
          onMuteToggle: () => muted++,
        ),
      ),
    );

    expect(tester.widget<IconButton>(find.byKey(play)).onPressed, isNull);
    await tester.tap(find.byKey(mute));
    expect(muted, 1);
  });

  testBothViewports('each button is at least a 44 x 44 tap target', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Center(
        child: PhotoClipControls(
          playing: false,
          muted: false,
          onPlayToggle: () {},
          onMuteToggle: () {},
        ),
      ),
      size: size,
    );

    for (final key in [play, mute]) {
      final box = tester.getSize(find.byKey(key));
      expect(box.width, greaterThanOrEqualTo(44));
      expect(box.height, greaterThanOrEqualTo(44));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps its scrim and white glyphs in the light theme', (
    tester,
  ) async {
    await pumpAt(
      tester,
      Center(
        child: PhotoClipControls(
          playing: false,
          muted: false,
          onPlayToggle: () {},
          onMuteToggle: () {},
        ),
      ),
      size: narrowViewport,
      brightness: Brightness.light,
    );

    expect(tester.widget<IconButton>(find.byKey(play)).color, Colors.white);
  });
}

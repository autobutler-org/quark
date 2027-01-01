import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The player's mute button and volume slider (#6087): the slider shows on a
/// computer at a desktop width only, each control calls back, and the
/// tooltips name the keys.
void main() {
  const mute = ValueKey('music_volume_mute');
  const slider = ValueKey('music_volume_slider');

  Widget control({
    double volume = 0.6,
    bool muted = false,
    VoidCallback? onToggleMute,
    ValueChanged<double>? onVolumeChanged,
  }) => Center(
    child: MusicVolumeControl(
      volume: volume,
      muted: muted,
      onToggleMute: onToggleMute ?? () {},
      onVolumeChanged: onVolumeChanged ?? (_) {},
    ),
  );

  testBothViewports('on a computer, the slider shows only when wide', (
    tester,
    size,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await pumpAt(tester, control(), size: size);

      expect(find.byKey(mute), findsOneWidget);
      expect(
        find.byKey(slider),
        size == wideViewport ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testBothViewports('a phone or tablet gets the mute button alone', (
    tester,
    size,
  ) async {
    for (final platform in const [TargetPlatform.android, TargetPlatform.iOS]) {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await pumpAt(tester, control(), size: size);

        expect(find.byKey(mute), findsOneWidget, reason: '$platform');
        expect(find.byKey(slider), findsNothing, reason: '$platform');
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }
  });

  testWidgets('reports a mute press and a level picked', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      var mutes = 0;
      final levels = <double>[];
      await pumpAt(
        tester,
        control(
          volume: 0.5,
          onToggleMute: () => mutes++,
          onVolumeChanged: levels.add,
        ),
      );

      await tester.tap(find.byKey(mute));
      final box = tester.getRect(find.byKey(slider));
      await tester.tapAt(Offset(box.right - 1, box.center.dy));

      expect(mutes, 1);
      expect(levels.last, 1);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('names the keys, and shows 0 while muted', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await pumpAt(tester, control());
      expect(find.byTooltip('Mute (M)'), findsOneWidget);
      expect(find.byTooltip('Volume (↑ ↓)'), findsOneWidget);
      expect(tester.widget<Slider>(find.byKey(slider)).value, 0.6);

      await pumpAt(tester, control(muted: true));
      expect(find.byTooltip('Unmute (M)'), findsOneWidget);
      expect(tester.widget<Slider>(find.byKey(slider)).value, 0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

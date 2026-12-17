import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _toggle = ValueKey('settings_music_eq');
const _preamp = ValueKey('settings_music_eq_preamp');
const _reset = ValueKey('settings_music_eq_reset');
const _help = ValueKey('settings_music_eq_help');
const _headroom = ValueKey('settings_music_eq_headroom');
ValueKey<String> _band(int i) => ValueKey('settings_music_eq_band_$i');
ValueKey<String> _preset(EqualizerPreset p) =>
    ValueKey('settings_music_eq_preset_${p.name}');

Widget _setting(
  EqualizerSettings settings, {
  bool hasLimiter = false,
  ValueChanged<EqualizerSettings>? onChanged,
}) => SingleChildScrollView(
  child: MusicEqualizerSetting(
    settings: settings,
    hasLimiter: hasLimiter,
    onChanged: onChanged,
  ),
);

/// The Settings section for the music equalizer (#4766).
void main() {
  testBothViewports('shows every band, preset and the help', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      _setting(
        EqualizerSettings(
          enabled: true,
          gainsDb: EqualizerPreset.moreBass.gainsDb,
        ),
        onChanged: (_) {},
      ),
      size: size,
    );

    for (var i = 0; i < EqualizerSettings.bandHz.length; i++) {
      expect(find.byKey(_band(i)), findsOneWidget);
    }
    for (final label in ['31', '1k', '16k', 'Bass', 'Treble']) {
      expect(find.text(label), findsOneWidget);
    }
    for (final preset in EqualizerPreset.values) {
      expect(find.byKey(_preset(preset)), findsOneWidget);
    }
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(_preset(EqualizerPreset.moreBass)))
          .selected,
      isTrue,
    );
    expect(find.byKey(_headroom), findsOneWidget);
    expect(find.textContaining('6 dB quieter'), findsOneWidget);
    expect(find.byKey(_preamp), findsOneWidget);
    expect(find.byKey(_reset), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('off shows only the switch', (tester, size) async {
    await pumpAt(
      tester,
      _setting(EqualizerSettings.off, onChanged: (_) {}),
      size: size,
    );

    expect(find.byKey(_toggle), findsOneWidget);
    expect(find.byKey(_band(0)), findsNothing);
    expect(find.byKey(_reset), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says plainly when there is no limiter', (tester) async {
    await pumpAt(tester, _setting(EqualizerSettings(enabled: true)));
    expect(
      tester.widget<Text>(find.byKey(_help)).data,
      contains('no limiter yet'),
    );

    await pumpAt(
      tester,
      _setting(EqualizerSettings(enabled: true), hasLimiter: true),
    );
    expect(
      tester.widget<Text>(find.byKey(_help)).data,
      allOf(contains('a limiter softens'), isNot(contains('no limiter'))),
    );
  });

  testWidgets('reports the switch, a preset, a band and the reset', (
    tester,
  ) async {
    final changes = <EqualizerSettings>[];
    final on = EqualizerSettings(enabled: true, preampDb: -3).withBand(9, 4);
    await pumpAt(tester, _setting(on, onChanged: changes.add));

    await tester.tap(find.byKey(_toggle));
    await tester.tap(find.byKey(_preset(EqualizerPreset.moreTreble)));
    await tester.drag(find.byKey(_band(0)), const Offset(0, -200));
    await tester.ensureVisible(find.byKey(_reset));
    await tester.tap(find.byKey(_reset));
    await tester.pump();

    expect(changes[0].enabled, isFalse);
    expect(changes[1].gainsDb, EqualizerPreset.moreTreble.gainsDb);
    expect(changes[1].preampDb, -3, reason: 'a preset keeps the level');
    expect(changes[2].gainsDb.first, greaterThan(0), reason: 'dragged up');
    expect(changes[2].gainsDb.last, 4, reason: 'other bands stay');
    expect(changes.last, EqualizerSettings(enabled: true));
  });

  testWidgets('reset is disabled when already normal', (tester) async {
    await pumpAt(
      tester,
      _setting(EqualizerSettings(enabled: true), onChanged: (_) {}),
    );
    expect(tester.widget<OutlinedButton>(find.byKey(_reset)).onPressed, isNull);
  });

  testWidgets('a null callback disables every control', (tester) async {
    await pumpAt(tester, _setting(EqualizerSettings(enabled: true)));

    expect(tester.widget<Slider>(find.byKey(_preamp)).onChanged, isNull);
    expect(
      tester
          .widget<Slider>(
            find.descendant(
              of: find.byKey(_band(4)),
              matching: find.byType(Slider),
            ),
          )
          .onChanged,
      isNull,
    );
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(_preset(EqualizerPreset.flat)))
          .onSelected,
      isNull,
    );
  });

  testWidgets('settles under reduced motion', (tester) async {
    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _setting(EqualizerSettings(enabled: true), onChanged: (_) {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The music equalizer's settings and presets (#4766).
void main() {
  test('starts off and flat, and an off equalizer applies nothing', () {
    final eq = EqualizerSettings();
    expect(eq.enabled, isFalse);
    expect(eq.gainsDb, List.filled(10, 0.0));
    expect(eq.isFlat, isTrue);
    expect(eq.isActive, isFalse);

    final off = EqualizerSettings(preampDb: -6, gainsDb: List.filled(10, 6));
    expect(off.isActive, isFalse);
    expect(off.appliedPreampDb, 0);
    expect(off.headroomDb, 0);
  });

  test('the applied preamp never lets the equalizer add gain', () {
    final boosted = EqualizerSettings(
      enabled: true,
      gainsDb: EqualizerPreset.moreBass.gainsDb,
    );
    expect(boosted.appliedPreampDb, -6, reason: 'room for the +6 band');
    expect(boosted.headroomDb, 6);

    final loudPreamp = EqualizerSettings(enabled: true, preampDb: 6);
    expect(loudPreamp.appliedPreampDb, 0, reason: 'never above 0 dB');
    expect(loudPreamp.headroomDb, 6);

    final cuts = EqualizerSettings(
      enabled: true,
      preampDb: -2,
      gainsDb: EqualizerPreset.lessBass.gainsDb,
    );
    expect(cuts.appliedPreampDb, -2, reason: 'cuts need no room');
    expect(cuts.headroomDb, 0);

    final quieter = EqualizerSettings(
      enabled: true,
      preampDb: -9,
      gainsDb: EqualizerPreset.moreBass.gainsDb,
    );
    expect(quieter.appliedPreampDb, -9, reason: 'already enough room');
    expect(quieter.headroomDb, 0);
  });

  test('gains stay within the range and a band changes alone', () {
    final eq = EqualizerSettings(
      enabled: true,
      gainsDb: List.filled(10, 40),
    ).withBand(3, -40).copyWith(preampDb: 99);
    expect(eq.gainsDb.first, 12);
    expect(eq.gainsDb[3], -12);
    expect(eq.preampDb, 12);
    expect(
      EqualizerSettings(gainsDb: [1, 2, 3]).gainsDb,
      List.filled(10, 0.0),
      reason: 'the wrong number of bands reads as flat',
    );
  });

  test('round-trips through JSON and reads junk as off', () {
    final eq = EqualizerSettings(
      enabled: true,
      preampDb: -3,
      gainsDb: EqualizerPreset.clearVoices.gainsDb,
    );
    expect(EqualizerSettings.fromJson(eq.toJson()), eq);
    expect(EqualizerSettings.fromJson('loud'), EqualizerSettings.off);
    expect(
      EqualizerSettings.fromJson({'enabled': true, 'gainsDb': 'x'}),
      EqualizerSettings(enabled: true),
    );
  });

  test('a preset is recognized by its bands', () {
    for (final preset in EqualizerPreset.values) {
      expect(preset.gainsDb, hasLength(EqualizerSettings.bandHz.length));
      expect(
        EqualizerPreset.matching(EqualizerSettings(gainsDb: preset.gainsDb)),
        preset,
      );
    }
    expect(
      EqualizerPreset.matching(EqualizerSettings().withBand(0, 1)),
      isNull,
    );
  });
}

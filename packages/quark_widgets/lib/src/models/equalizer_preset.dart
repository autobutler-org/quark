import 'package:flutter/foundation.dart';

import 'equalizer_settings.dart';

/// A ready-made shape for the music equalizer's ten bands (#4766), named for
/// what it sounds like rather than for a kind of music.
enum EqualizerPreset {
  /// Every band at zero: the music as it was made.
  flat('Normal', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),

  /// More low end, for small speakers and thin-sounding recordings.
  moreBass('More bass', [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),

  /// Less low end, for boomy rooms and speakers.
  lessBass('Less bass', [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),

  /// More high end, for dull or muffled recordings.
  moreTreble('More treble', [0, 0, 0, 0, 0, 0, 2, 4, 5, 6]),

  /// The middle brought forward, so speech and singing are easier to hear.
  clearVoices('Clearer voices', [-2, -2, -1, 0, 2, 4, 4, 3, 1, 0]),

  /// The very low end trimmed and the middle lifted, for a phone or laptop
  /// speaker that cannot play deep bass.
  smallSpeakers('Small speakers', [-4, -2, 2, 3, 2, 1, 0, 1, 2, 2]);

  const EqualizerPreset(this.label, this.gainsDb);

  /// The preset's name, as a person reads it.
  final String label;

  /// Each band's gain in dB, one per [EqualizerSettings.bandHz].
  final List<double> gainsDb;

  /// The preset whose bands [settings] has, or null when the bands are the
  /// user's own.
  static EqualizerPreset? matching(EqualizerSettings settings) {
    for (final preset in values) {
      if (listEquals(preset.gainsDb, settings.gainsDb)) return preset;
    }
    return null;
  }
}

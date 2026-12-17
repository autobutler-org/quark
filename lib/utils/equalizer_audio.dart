import 'dart:math' as math;

import 'package:quark_widgets/quark_widgets.dart' show EqualizerSettings;

/// How the music engines turn [EqualizerSettings] into what their audio
/// stacks take (#4766).
///
/// Every band is a peaking filter one octave wide, on native builds and the
/// web alike, so the two sound the same.
abstract final class EqualizerAudio {
  /// A peaking filter's Q for a band one octave wide.
  static const octaveQ = math.sqrt2;

  /// [db] as an amplitude factor: 0 dB is 1.
  static double linear(double db) => math.pow(10, db / 20).toDouble();

  /// libmpv's `af` property for [settings]: one `equalizer` filter per band
  /// that is not at zero, chained, or empty when the equalizer does nothing.
  ///
  /// The audio-only libmpv builds `media_kit` ships carry FFmpeg's
  /// `equalizer` filter but no limiter, compressor or shelf, so this is all
  /// the filtering native builds do; the preamp goes through the volume
  /// ([mpvVolume]).
  static String mpvAudioFilter(EqualizerSettings settings) {
    if (!settings.isActive) return '';
    return [
      for (final (i, hz) in EqualizerSettings.bandHz.indexed)
        if (settings.gainsDb[i] != 0)
          'lavfi-equalizer=f=$hz:t=o:w=1:'
              'g=${settings.gainsDb[i].toStringAsFixed(1)}',
    ].join(',');
  }

  /// libmpv's `volume`, 0 to 100, that plays at [amplitude] times the
  /// track's own level. libmpv's volume is cubic, 100 times the cube root
  /// of the amplitude, so 50 is about -18 dB rather than -6 dB.
  static double mpvVolume(double amplitude) {
    final a = amplitude.clamp(0.0, 1.0).toDouble();
    return 100 * math.pow(a, 1 / 3).toDouble();
  }
}

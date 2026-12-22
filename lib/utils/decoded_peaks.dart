import 'dart:math' as math;
import 'dart:typed_data';

import 'package:quark/utils/wav_peaks.dart';

/// Turns audio a platform decoder has already decoded into the peaks the
/// Quark keeps for a recording (#4929): at most [WavPeaks.count] of them, each
/// the loudest sample in an equal stretch, from 0 (silence) to 255 (full
/// scale), as [WavPeaks] measures a WAV.
class DecodedPeaks {
  DecodedPeaks._();

  /// The peaks of [channels], one list of samples from -1 to 1 for each, or
  /// null when they hold no samples.
  static Uint8List? fromSamples(List<Float32List> channels) {
    if (channels.isEmpty) return null;
    final peaks = _loudest(
      channels.map((c) => c.length).reduce(math.min),
      (i) => channels.fold(0, (loudest, c) => math.max(loudest, c[i].abs())),
    );
    return peaks == null
        ? null
        : Uint8List.fromList([
            for (final peak in peaks) (peak.clamp(0.0, 1.0) * 255).round(),
          ]);
  }

  /// The peaks of [windows], the loudest sample of each short window of a
  /// recording from 0 to 255, however many the recording ran to, or null when
  /// there are none.
  static Uint8List? fromWindows(Uint8List windows) {
    final peaks = _loudest(windows.length, (i) => windows[i].toDouble());
    return peaks == null
        ? null
        : Uint8List.fromList([for (final peak in peaks) peak.round()]);
  }

  static Float64List? _loudest(int length, double Function(int) at) {
    if (length == 0) return null;
    final buckets = math.min(WavPeaks.count, length);
    final peaks = Float64List(buckets);
    for (var i = 0; i < length; i++) {
      final bucket = i * buckets ~/ length;
      peaks[bucket] = math.max(peaks[bucket], at(i));
    }
    return peaks;
  }
}

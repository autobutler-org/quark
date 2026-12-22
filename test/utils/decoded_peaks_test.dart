import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/decoded_peaks.dart';
import 'package:quark/utils/wav_peaks.dart';

/// #4929: decoded audio comes down to the peaks the Quark keeps.
void main() {
  test('each peak is the loudest sample of its stretch in any channel', () {
    final left = Float32List(WavPeaks.count * 10);
    final right = Float32List(WavPeaks.count * 10);
    left[5] = -0.5;
    right[WavPeaks.count * 10 - 1] = 1;

    final peaks = DecodedPeaks.fromSamples([left, right])!;

    expect(peaks, hasLength(WavPeaks.count));
    expect(peaks.first, 128);
    expect(peaks.last, 255);
    expect(peaks.sublist(1, WavPeaks.count - 1), everyElement(0));
  });

  test('samples past full scale are held to it', () {
    expect(
      DecodedPeaks.fromSamples([
        Float32List.fromList([1.5, -2]),
      ]),
      [255, 255],
    );
  });

  test('windows of a long recording come down to the same count', () {
    final windows = Uint8List(WavPeaks.count * 3 + 1)..[4] = 200;

    final peaks = DecodedPeaks.fromWindows(windows)!;

    expect(peaks, hasLength(WavPeaks.count));
    expect(peaks[1], 200);
  });

  test('a short recording keeps a peak for each window', () {
    expect(DecodedPeaks.fromWindows(Uint8List.fromList([1, 2, 3])), [1, 2, 3]);
  });

  test('nothing decoded measures to nothing', () {
    expect(DecodedPeaks.fromSamples([]), isNull);
    expect(DecodedPeaks.fromSamples([Float32List(0)]), isNull);
    expect(DecodedPeaks.fromWindows(Uint8List(0)), isNull);
  });
}

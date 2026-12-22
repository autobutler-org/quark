import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/audio_waveform_controller.dart';
import 'package:quark/services/audio_peaks_service.dart';

/// #4929: the waveform is read from the Quark, measured here only when the
/// Quark has none and this device can, and handed back to be kept.
void main() {
  late List<String> fetched;
  late List<String> measured;
  late List<(String, Uint8List)> uploaded;

  AudioWaveformController controller({
    bool decodes = false,
    Map<String, Uint8List> kept = const {},
    Future<Uint8List?> Function(String relPath, bool Function() canceled)?
    measure,
    Object? fetchError,
    Object? uploadError,
  }) {
    final c = AudioWaveformController(
      fetch: (relPath, {serial}) async {
        fetched.add(relPath);
        if (fetchError != null) throw fetchError;
        return kept[relPath];
      },
      measure: (relPath, {serial, canceled}) async {
        measured.add(relPath);
        return measure == null
            ? Uint8List.fromList([0, 64, 128])
            : measure(relPath, canceled!);
      },
      upload: (relPath, peaks, {serial}) async {
        if (uploadError != null) throw uploadError;
        uploaded.add((relPath, peaks));
      },
      canMeasure: (relPath) =>
          AudioPeaksService.canMeasure(relPath, decodes: decodes),
    );
    addTearDown(c.dispose);
    return c;
  }

  setUp(() {
    fetched = [];
    measured = [];
    uploaded = [];
  });

  test(
    'kept peaks are shown, scaled to the loudest, and not measured',
    () async {
      final c = controller(
        kept: {
          'Memos/a.m4a': Uint8List.fromList([0, 50, 100]),
        },
      );

      await c.load('Memos/a.m4a');

      expect(c.peaks, [0, 0.5, 1]);
      expect(measured, isEmpty);
      expect(uploaded, isEmpty);
    },
  );

  test('a WAV with none is measured, shown and kept', () async {
    final c = controller();

    await c.load('Memos/b.WAV');
    await Future<void>.delayed(Duration.zero);

    expect(measured, ['Memos/b.WAV']);
    expect(c.peaks, [0, 0.5, 1]);
    expect(uploaded.single.$1, 'Memos/b.WAV');
    expect(uploaded.single.$2, [0, 64, 128]);
  });

  test('a compressed file with none is measured where it decodes', () async {
    final c = controller(decodes: true);

    await c.load('Memos/c.m4a');
    await Future<void>.delayed(Duration.zero);

    expect(measured, ['Memos/c.m4a']);
    expect(c.peaks, [0, 0.5, 1]);
    expect(uploaded.single.$1, 'Memos/c.m4a');
  });

  test('a file the platform cannot decode keeps the progress bar', () async {
    final c = controller(
      decodes: true,
      measure: (relPath, canceled) async => throw Exception('no decoder'),
    );

    await c.load('Memos/c.opus');

    expect(c.peaks, isNull);
    expect(uploaded, isEmpty);
  });

  test('with no decoder a compressed file keeps the progress bar', () async {
    final c = controller();

    await c.load('Memos/c.opus');

    expect(measured, isEmpty);
    expect(c.peaks, isNull);
  });

  test('a refused upload still shows the measurement', () async {
    final c = controller(uploadError: Exception('403'));

    await c.load('Memos/b.wav');
    await Future<void>.delayed(Duration.zero);

    expect(c.peaks, isNotNull);
  });

  test('a failed read shows no waveform', () async {
    final c = controller(fetchError: Exception('offline'));

    await c.load('Memos/b.wav');

    expect(c.peaks, isNull);
    expect(measured, isEmpty);
  });

  test('moving on abandons the measurement under way', () async {
    final measuring = Completer<Uint8List?>();
    bool Function()? canceled;
    final c = controller(
      kept: {
        'Memos/next.m4a': Uint8List.fromList([10]),
      },
      measure: (relPath, isCanceled) {
        canceled = isCanceled;
        return measuring.future;
      },
    );

    final first = c.load('Memos/long.wav');
    await Future<void>.delayed(Duration.zero);
    await c.load('Memos/next.m4a');
    expect(canceled!(), isTrue);
    measuring.complete(Uint8List.fromList([255]));
    await first;

    expect(c.peaks, [1]);
    expect(uploaded, isEmpty);
  });

  test('a WAV is always measurable, m4a and opus only with a decoder', () {
    for (final decodes in [true, false]) {
      bool can(String relPath) =>
          AudioPeaksService.canMeasure(relPath, decodes: decodes);
      expect(can('a/b.wav'), isTrue);
      expect(can('a/b.WAVE'), isTrue);
      expect(can('a/b.M4A'), decodes);
      expect(can('a/wav.opus'), decodes);
      expect(can('a/b.mp3'), isFalse);
    }
  });
}

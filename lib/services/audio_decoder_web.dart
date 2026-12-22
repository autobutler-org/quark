import 'dart:js_interop';
import 'dart:typed_data';

import 'package:quark/utils/decoded_peaks.dart';
import 'package:web/web.dart' as web;

/// Every browser decodes the audio it can play.
bool get canDecodeAudioPlatform => true;

/// The longest recording measured in a browser. `decodeAudioData` holds a
/// whole recording's samples in memory at once, at the file's own rate before
/// it resamples: around 170 MB for this long in mono at 48 kHz.
const Duration maxDecodedDuration = Duration(minutes: 15);

/// The rate the samples are kept at, the lowest every browser takes: plenty
/// for the shape of a waveform.
const int _sampleRate = 8000;

/// Decodes [bytes] with the browser's own decoder and measures the samples.
/// A recording longer than [maxDecodedDuration] is not decoded, and one in a
/// format this browser cannot play throws.
Future<Uint8List?> decodeAudioPeaksPlatform(
  Stream<List<int>> bytes,
  String name, {
  required bool Function() canceled,
}) async {
  final file = BytesBuilder(copy: false);
  await for (final chunk in bytes) {
    if (canceled()) return null;
    file.add(chunk);
  }
  final data = file.takeBytes();
  if (canceled() || data.isEmpty) return null;
  final seconds = await _durationInSeconds(data, name);
  if (canceled() || !(seconds <= maxDecodedDuration.inSeconds)) return null;
  final context = web.OfflineAudioContext(1.toJS, 1, _sampleRate);
  final decoded = await context.decodeAudioData(data.buffer.toJS).toDart;
  if (canceled()) return null;
  return DecodedPeaks.fromSamples([
    for (var channel = 0; channel < decoded.numberOfChannels; channel++)
      decoded.getChannelData(channel).toDart,
  ]);
}

/// How long the recording in [data] plays, read from its headers without
/// decoding it: infinite or NaN when they do not say.
Future<double> _durationInSeconds(Uint8List data, String name) async {
  final type = name.toLowerCase().endsWith('.opus') ? 'audio/ogg' : 'audio/mp4';
  final url = web.URL.createObjectURL(
    web.Blob([data.toJS].toJS, web.BlobPropertyBag(type: type)),
  );
  final audio = web.HTMLAudioElement()..preload = 'metadata';
  try {
    final loaded = audio.onLoadedMetadata.first;
    final failed = audio.onError.first.then<web.Event>(
      (_) => throw FormatException('This browser cannot play $type'),
    );
    audio.src = url;
    await Future.any([loaded, failed]);
    return audio.duration;
  } finally {
    audio.removeAttribute('src');
    web.URL.revokeObjectURL(url);
  }
}

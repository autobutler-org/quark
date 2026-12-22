/// Measures the waveform of a compressed recording with the decoder the
/// platform ships (#4929), so neither the Quark (#2378) nor a bundled library
/// decodes any audio.
///
/// iOS reads the file through AVAudioFile and Android through MediaExtractor
/// and MediaCodec, on the app's `org.autobutler.quark/audio_peaks` channel.
/// The web uses `decodeAudioData`. Other platforms measure nothing. A
/// recording the platform has no decoder for throws or measures to null, and
/// the player keeps its progress bar.
library;

import 'dart:typed_data';

import 'package:quark/services/audio_decoder_io.dart'
    if (dart.library.js_interop) 'package:quark/services/audio_decoder_web.dart'
    as platform;

/// Whether this platform has a decoder to measure with at all.
bool get canDecodeAudio => platform.canDecodeAudioPlatform;

/// The peaks of the recording [name], whose whole file is [bytes], or null
/// when it cannot be measured. [canceled] is asked as the bytes arrive; once
/// it says yes the stream is let go and nothing is measured.
Future<Uint8List?> decodeAudioPeaks(
  Stream<List<int>> bytes,
  String name, {
  required bool Function() canceled,
}) => platform.decodeAudioPeaksPlatform(bytes, name, canceled: canceled);

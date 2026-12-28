import 'dart:js_interop';

import 'package:http/http.dart' as http;
import 'package:record/record.dart';
import 'package:web/web.dart' as web;

/// The browser half of `VoiceMemoRecorder`: a mono 16 kHz WAV, which the
/// Quark's trim job cuts by its samples (#4930).
///
/// record_web records WAV through an AudioWorklet that resamples and remixes
/// the microphone to this config, then its `WavEncoder` puts a 44-byte
/// RIFF header (`fmt ` PCM, 16-bit) in front of the samples and hands back
/// an object URL for the `Blob`.
bool get voiceMemoSupported => true;

/// The extension of a memo recorded here.
const String voiceMemoExtension = 'wav';

/// Mono 16-bit PCM at 16 kHz: about 115 MB for a spoken hour.
const RecordConfig voiceMemoConfig = RecordConfig(
  encoder: AudioEncoder.wav,
  numChannels: 1,
  sampleRate: 16000,
);

/// record_web keeps the recording in memory, so it takes no path.
Future<String> voiceMemoTempPath([
  String extension = voiceMemoExtension,
]) async => '';

/// The recording behind the object URL [location] as an upload called
/// [name]. `package:http`'s browser client sends a body whole either way.
///
/// api: none
Future<http.MultipartFile> voiceMemoUpload(String location, String name) async {
  final response = await web.window.fetch(location.toJS).toDart;
  final buffer = await response.arrayBuffer().toDart;
  return http.MultipartFile.fromBytes(
    'files',
    buffer.toDart.asUint8List(),
    filename: name,
  );
}

/// Lets the browser free the recording behind the object URL [location].
Future<void> releaseVoiceMemo(String location) async =>
    web.URL.revokeObjectURL(location);

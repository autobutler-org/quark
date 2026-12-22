import 'dart:io';

import 'package:flutter/services.dart';
import 'package:quark/utils/decoded_peaks.dart';

/// The app's own iOS and Android channel. Its `measure` takes a file's `path`
/// and answers with one byte for each hundredth of a second, the loudest
/// sample in it from 0 to 255, or null for a file the phone cannot decode.
const audioPeaksChannel = MethodChannel('org.autobutler.quark/audio_peaks');

/// iOS and Android decode audio through [audioPeaksChannel]; desktops do not.
bool get canDecodeAudioPlatform => Platform.isIOS || Platform.isAndroid;

/// Writes [bytes] to a temporary file as they arrive, since the phones'
/// decoders read a file, and measures that. The file keeps [name]'s
/// extension, which AVAudioFile goes by, and is deleted afterwards.
Future<Uint8List?> decodeAudioPeaksPlatform(
  Stream<List<int>> bytes,
  String name, {
  required bool Function() canceled,
}) async {
  final dir = await Directory.systemTemp.createTemp('quark_waveform_');
  try {
    final extension = name.split('.').last.toLowerCase();
    final path = '${dir.path}/recording.$extension';
    if (!await _write(bytes, File(path), canceled)) return null;
    final windows = await audioPeaksChannel.invokeMethod<Uint8List>('measure', {
      'path': path,
    });
    return windows == null ? null : DecodedPeaks.fromWindows(windows);
  } finally {
    await dir.delete(recursive: true);
  }
}

/// Writes [bytes] to [file], a chunk at a time; false once [canceled].
Future<bool> _write(
  Stream<List<int>> bytes,
  File file,
  bool Function() canceled,
) async {
  final out = await file.open(mode: FileMode.write);
  try {
    await for (final chunk in bytes) {
      if (canceled()) return false;
      await out.writeFrom(chunk);
    }
    return !canceled();
  } finally {
    await out.close();
  }
}

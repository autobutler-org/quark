import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// The `dart:io` half of `VoiceMemoRecorder`: an AAC `.m4a` in a temporary
/// file, recorded everywhere but on Linux.
///
/// Each writes an ordinary MP4, not a fragmented one (AVAudioFile as an M4A on
/// iOS and macOS, MediaMuxer on Android, Media Foundation on Windows), which
/// the Quark's trim job cuts. On Linux `record` needs command-line
/// tools installed, so it does not offer Record.
bool get voiceMemoSupported => defaultTargetPlatform != TargetPlatform.linux;

/// The extension of a memo recorded here.
const String voiceMemoExtension = 'm4a';

/// Mono AAC at a bitrate that keeps a spoken hour near 30 MB.
const RecordConfig voiceMemoConfig = RecordConfig(
  encoder: AudioEncoder.aacLc,
  numChannels: 1,
  bitRate: 64000,
);

/// A new temporary file for the recording to be written to.
Future<String> voiceMemoTempPath([
  String extension = voiceMemoExtension,
]) async {
  final dir = await getTemporaryDirectory();
  final stamp = DateTime.now().microsecondsSinceEpoch;
  return '${dir.path}/quark_voice_memo_$stamp.$extension';
}

/// The recording at [location] as an upload called [name], read from disk as
/// it is sent rather than held whole.
Future<http.MultipartFile> voiceMemoUpload(String location, String name) =>
    http.MultipartFile.fromPath('files', location, filename: name);

/// Deletes the temporary file at [location], if it is still there.
Future<void> releaseVoiceMemo(String location) async {
  try {
    await File(location).delete();
  } on FileSystemException {
    // Already gone, or the OS cleared its temporary folder first.
  }
}

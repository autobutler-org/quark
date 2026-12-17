import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// The `dart:io` half of `VoiceMemoRecorder`: an AAC `.m4a` in a temporary
/// file, recorded on iOS and Android.
///
/// Both write an ordinary MP4, not a fragmented one (AVAudioFile as an M4A on
/// iOS, MediaMuxer on Android), which the Quark's trim job cuts. Desktop
/// platforms would need a command-line recorder installed, so they do not
/// offer Record.
bool get voiceMemoSupported => Platform.isIOS || Platform.isAndroid;

/// The extension of a memo recorded here.
const String voiceMemoExtension = 'm4a';

/// Mono AAC at a bitrate that keeps a spoken hour near 30 MB.
const RecordConfig voiceMemoConfig = RecordConfig(
  encoder: AudioEncoder.aacLc,
  numChannels: 1,
  bitRate: 64000,
);

/// A new temporary file for the recording to be written to.
Future<String> voiceMemoTempPath() async {
  final dir = await getTemporaryDirectory();
  final stamp = DateTime.now().microsecondsSinceEpoch;
  return '${dir.path}/quark_voice_memo_$stamp.$voiceMemoExtension';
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

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// The `dart:io` half of `VoiceMemoRecorder`: an AAC `.m4a` in a temporary
/// file.
///
/// Each writes an ordinary MP4, not a fragmented one (AVAudioFile as an M4A on
/// iOS and macOS, MediaMuxer on Android, Media Foundation on Windows, and
/// `parecord` piped into `ffmpeg` on Linux), which the Quark's trim job cuts.
///
/// On Linux `record_linux` spawns two external command-line tools that neither
/// the AppImage nor the Nix desktop package bundles: `parecord` (from
/// `pulseaudio-utils` or `pipewire-pulse`) to capture PCM and `ffmpeg` to
/// encode `.m4a` AAC. Recording is offered on Linux when both executables are
/// found on `PATH` (#6038).
bool get voiceMemoSupported =>
    defaultTargetPlatform != TargetPlatform.linux ||
    (debugLinuxVoiceToolsOverride ?? _linuxToolsInstalled);

/// Overrides Linux voice-tool detection in tests.
@visibleForTesting
bool? debugLinuxVoiceToolsOverride;

String? _checkedPath;
bool? _cachedLinuxTools;

bool get _linuxToolsInstalled {
  final current = Platform.environment['PATH'] ?? '';
  if (_checkedPath != current || _cachedLinuxTools == null) {
    _checkedPath = current;
    _cachedLinuxTools = hasLinuxVoiceTools(path: current);
  }
  return _cachedLinuxTools!;
}

/// Whether `record_linux`'s required `parecord` and `ffmpeg` executables exist
/// on [path] (or `PATH` when null).
@visibleForTesting
bool hasLinuxVoiceTools({String? path}) {
  final dirs = (path ?? Platform.environment['PATH'] ?? '')
      .split(':')
      .where((d) => d.isNotEmpty)
      .toList();
  bool has(String binary) => dirs.any((dir) {
    final stat = File('$dir/$binary').statSync();
    return stat.type == FileSystemEntityType.file && (stat.mode & 0x49) != 0;
  });
  return has('parecord') && has('ffmpeg');
}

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

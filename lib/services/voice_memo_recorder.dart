import 'package:http/http.dart' as http;
import 'package:quark/services/voice_memo_recorder_io.dart'
    if (dart.library.js_interop) 'package:quark/services/voice_memo_recorder_web.dart'
    as platform;
import 'package:record/record.dart';

/// A recorded voice memo, ready to upload as [file].
///
/// [release] frees what the recording left behind once it has been sent or
/// given up on: the temporary file on a phone, the object URL on the web.
class VoiceMemoTake {
  /// Wraps [file], whose leftovers [release] frees.
  const VoiceMemoTake({required this.file, required this.release});

  /// The memo as the `files` part of an upload.
  final http.MultipartFile file;

  /// Frees the recording's temporary file or object URL.
  final Future<void> Function() release;
}

/// Records one voice memo at a time from the microphone (#4930), with the
/// `record` plugin.
///
/// In an app the memo is AAC in an `.m4a`, written to a temporary
/// file and uploaded from it a piece at a time. On the web it is WAV, mono at
/// 16 kHz: record_web's own encoder writes a 44-byte header and 16-bit PCM,
/// which the Quark's trim job cuts by its samples. A browser's native
/// recording is streamed WebM, which cannot be trimmed. The parts that differ
/// live in `voice_memo_recorder_io.dart` and `voice_memo_recorder_web.dart`.
///
/// A test fakes this with `implements VoiceMemoRecorder`.
class VoiceMemoRecorder {
  /// Records through [recorder], or a new [AudioRecorder].
  VoiceMemoRecorder({AudioRecorder? recorder})
    : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;

  /// Whether this platform records voice memos (on Linux, when `parecord` and
  /// `ffmpeg` are on `PATH`).
  static bool get isSupported => platform.voiceMemoSupported;

  /// The extension a memo is saved with, without the dot: `m4a` or `wav`.
  static String get extension => platform.voiceMemoExtension;

  /// Whether the microphone may be used, asking the user the first time.
  Future<bool> hasPermission() => _recorder.hasPermission();

  /// Starts recording.
  Future<void> start() async {
    await _recorder.start(
      platform.voiceMemoConfig,
      path: await platform.voiceMemoTempPath(),
    );
  }

  /// Stops recording and returns the memo as an upload called [name], or
  /// null when nothing was recorded.
  Future<VoiceMemoTake?> stop(String name) async {
    final location = await _recorder.stop();
    if (location == null || location.isEmpty) return null;
    return VoiceMemoTake(
      file: await platform.voiceMemoUpload(location, name),
      release: () => platform.releaseVoiceMemo(location),
    );
  }

  /// Stops recording and throws the recording away.
  Future<void> cancel() => _recorder.cancel();

  /// Stops any recording and frees the microphone.
  Future<void> dispose() => _recorder.dispose();
}

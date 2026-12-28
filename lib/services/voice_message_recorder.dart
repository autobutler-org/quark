import 'dart:async';
import 'dart:typed_data';

import 'package:quark/services/voice_memo_recorder.dart';
import 'package:quark/services/voice_memo_recorder_io.dart'
    if (dart.library.js_interop) 'package:quark/services/voice_memo_recorder_web.dart'
    as platform;
import 'package:record/record.dart';

/// A finished recording: its [bytes], and the [mime] type and file
/// [extension] of the format they are in.
typedef VoiceMessageTake = ({Uint8List bytes, String mime, String extension});

/// Records one chat voice message from the microphone (#5837), with the
/// `record` plugin.
///
/// It asks for [aac], and for [wav] where the platform can't record that,
/// such as Firefox. The parts that differ between a file and an object URL
/// are the voice memo's, `voice_memo_recorder_io.dart` and
/// `voice_memo_recorder_web.dart`.
///
/// A test fakes this with `implements VoiceMessageRecorder`, or the plugin
/// under it with [recorder].
class VoiceMessageRecorder {
  /// Records through [recorder], or a new [AudioRecorder].
  VoiceMessageRecorder({AudioRecorder? recorder})
    : _recorder = recorder ?? AudioRecorder();

  /// AAC-LC in an `.m4a`. The one sample rate lets several messages be
  /// joined into one file; a browser records at the microphone's own.
  static const RecordConfig aac = RecordConfig(
    encoder: AudioEncoder.aacLc,
    numChannels: 1,
    bitRate: 64000,
    sampleRate: 48000,
  );

  /// The WAV a voice memo is on the web, about 2 MB a minute.
  static const RecordConfig wav = RecordConfig(
    encoder: AudioEncoder.wav,
    numChannels: 1,
    sampleRate: 16000,
  );

  /// How often [levels] reports.
  static const Duration levelInterval = Duration(milliseconds: 100);

  /// The quietest sound that still shows, in dBFS.
  static const double _floorDb = -50;

  final AudioRecorder _recorder;
  final _interrupted = StreamController<void>.broadcast();
  final _subscriptions = <StreamSubscription<Object?>>[];
  RecordConfig _config = aac;
  String? _endedAt;

  /// Whether this platform records voice messages.
  static bool get isSupported => VoiceMemoRecorder.isSupported;

  /// Whether the microphone may be used, asking the user the first time.
  Future<bool> hasPermission() => _recorder.hasPermission();

  /// How loud it is, from 0 to 1, every [levelInterval] while recording.
  Stream<double> get levels => _recorder
      .onAmplitudeChanged(levelInterval)
      .map((level) => (1 - level.current / _floorDb).clamp(0.0, 1.0));

  /// Fires when something else ends the recording: a phone call, or the
  /// microphone being unplugged. [stop] still has what was recorded.
  Stream<void> get interrupted => _interrupted.stream;

  /// Starts recording.
  Future<void> start() async {
    _config = await _recorder.isEncoderSupported(AudioEncoder.aacLc)
        ? aac
        : wav;
    _subscriptions.addAll([
      _recorder.onStateChanged().listen((state) {
        if (state != RecordState.record) _interrupted.add(null);
      }),
      _recorder.onStopped().listen((ended) => _endedAt = ended.path),
    ]);
    await _recorder.start(
      _config,
      path: await platform.voiceMemoTempPath(_extension),
    );
  }

  String get _extension => _config == aac ? 'm4a' : 'wav';

  /// Stops recording and reads what was recorded, or null when that is
  /// nothing.
  Future<VoiceMessageTake?> stop() async {
    final location = await _recorder.stop() ?? _endedAt;
    if (location == null || location.isEmpty) return null;
    try {
      final file = await platform.voiceMemoUpload(location, 'voice');
      final bytes = await file.finalize().toBytes();
      if (bytes.isEmpty) return null;
      return (
        bytes: bytes,
        mime: _config == aac ? 'audio/mp4' : 'audio/wav',
        extension: _extension,
      );
    } finally {
      await platform.releaseVoiceMemo(location);
    }
  }

  /// Stops recording and throws the recording away.
  Future<void> cancel() => _recorder.cancel();

  /// Stops any recording and frees the microphone.
  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_interrupted.close());
    await _recorder.dispose();
  }
}

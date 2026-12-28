import 'dart:async';
import 'dart:typed_data';

import 'package:quark/services/voice_message_recorder.dart';

/// A microphone for chat voice messages that grants or refuses permission,
/// and hands back [take].
class FakeVoiceMessageRecorder implements VoiceMessageRecorder {
  FakeVoiceMessageRecorder({this.granted = true});

  bool granted;
  Object? startError;

  /// Holds [start] until completed.
  Completer<void>? starting;
  VoiceMessageTake? take = (
    bytes: Uint8List.fromList([1, 2, 3]),
    mime: 'audio/mp4',
    extension: 'm4a',
  );
  final calls = <String>[];
  final _levels = StreamController<double>.broadcast(sync: true);
  final _interrupted = StreamController<void>.broadcast(sync: true);

  /// Reports [level] as the loudness now.
  void hear(double level) => _levels.add(level);

  /// Ends the recording as a phone call does.
  void interrupt() => _interrupted.add(null);

  @override
  Stream<double> get levels => _levels.stream;

  @override
  Stream<void> get interrupted => _interrupted.stream;

  @override
  Future<bool> hasPermission() async {
    calls.add('permission');
    return granted;
  }

  @override
  Future<void> start() async {
    calls.add('start');
    if (startError case final error?) throw error;
    await starting?.future;
  }

  @override
  Future<VoiceMessageTake?> stop() async {
    calls.add('stop');
    return take;
  }

  @override
  Future<void> cancel() async => calls.add('cancel');

  @override
  Future<void> dispose() async => calls.add('dispose');
}

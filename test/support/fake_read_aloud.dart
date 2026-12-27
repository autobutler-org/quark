import 'dart:async';

import 'package:quark/services/read_aloud_audio_session.dart';
import 'package:quark/services/read_aloud_engine.dart';

/// In-memory fake [ReadAloudEngine] that records spoken utterances and exposes
/// helpers to emit word boundaries, completions, and errors.
class FakeReadAloudEngine implements ReadAloudEngine {
  /// Creates a fake engine with optional [supported] flag and local [voices].
  FakeReadAloudEngine({this.supported = true, this.voices = const []});

  /// Whether this engine reports platform support.
  final bool supported;

  /// On-device voices returned by [getLocalVoices].
  List<ReadAloudVoice> voices;

  /// Recorded [speak] calls in order.
  final List<({String text, double speed, ReadAloudVoice? voice})> spoken = [];

  /// Text of every recorded [speak] call in order.
  List<String> get spokenTexts => [for (final s in spoken) s.text];

  /// Number of calls to [stop].
  int stopCount = 0;

  /// Whether [dispose] has been called.
  bool disposed = false;

  final _words = StreamController<ReadAloudWordBoundary>.broadcast();
  final _completions = StreamController<void>.broadcast();
  final _errors = StreamController<Object>.broadcast();

  @override
  bool get isSupported => supported;

  @override
  Future<List<ReadAloudVoice>> getLocalVoices() async => voices;

  @override
  Future<void> speak(
    String text, {
    required double speed,
    ReadAloudVoice? voice,
  }) async {
    spoken.add((text: text, speed: speed, voice: voice));
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  /// Emits a word boundary spanning `[start, end)`.
  void emitWord(int start, int end) =>
      _words.add(ReadAloudWordBoundary(start: start, end: end));

  /// Emits utterance completion.
  void emitComplete() => _completions.add(null);

  /// Emits synthesis error [err].
  void emitError(Object err) => _errors.add(err);

  @override
  Stream<ReadAloudWordBoundary> get wordBoundaries => _words.stream;

  @override
  Stream<void> get completions => _completions.stream;

  @override
  Stream<Object> get errors => _errors.stream;

  @override
  void dispose() {
    disposed = true;
    unawaited(_words.close());
    unawaited(_completions.close());
    unawaited(_errors.close());
  }
}

/// In-memory fake [ReadAloudAudioSession] that records configuration and active
/// transitions and emits simulated audio-session interruptions.
class FakeReadAloudAudioSession implements ReadAloudAudioSession {
  /// Number of calls to [configureForSpeech].
  int configureCount = 0;

  /// Values passed to [setActive], in order.
  final List<bool> activeHistory = [];

  /// Whether [dispose] has been called.
  bool disposed = false;

  final _noisy = StreamController<void>.broadcast();
  final _interruption = StreamController<void>.broadcast();

  @override
  Future<void> configureForSpeech() async => configureCount++;

  @override
  Future<void> setActive(bool active) async => activeHistory.add(active);

  /// Simulates headphones unplugging or Bluetooth disconnecting.
  void emitNoisy() => _noisy.add(null);

  /// Simulates an OS audio interruption beginning.
  void emitInterruption() => _interruption.add(null);

  @override
  Stream<void> get becomingNoisy => _noisy.stream;

  @override
  Stream<void> get interruptionBegan => _interruption.stream;

  @override
  void dispose() {
    disposed = true;
    unawaited(_noisy.close());
    unawaited(_interruption.close());
  }
}

import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

/// Audio-session etiquette for Read Aloud (#4912): configures speech audio
/// focus on iOS and Android and reports headphone-unplug (`becomingNoisy`) and
/// incoming-call/alarm (`interruptionBegin`) events so Read Aloud pauses
/// cleanly.
abstract class ReadAloudAudioSession {
  /// Creates the platform audio session via [create].
  factory ReadAloudAudioSession() => create();

  /// Factory swapped by tests so headless suites never touch platform channels.
  @visibleForTesting
  static ReadAloudAudioSession Function() create = _createDefault;

  static ReadAloudAudioSession _createDefault() {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.android)) {
      return const _NoopReadAloudAudioSession();
    }
    return _PlatformReadAloudAudioSession();
  }

  /// Configures the platform audio session for spoken audio playback.
  Future<void> configureForSpeech();

  /// Marks the speech audio session active or inactive.
  Future<void> setActive(bool active);

  /// Fires when wired headphones are unplugged or Bluetooth audio disconnects.
  Stream<void> get becomingNoisy;

  /// Fires when an OS audio interruption (such as a phone call or alarm)
  /// begins.
  Stream<void> get interruptionBegan;

  /// Releases stream subscriptions.
  void dispose();
}

class _PlatformReadAloudAudioSession implements ReadAloudAudioSession {
  final _becomingNoisy = StreamController<void>.broadcast();
  final _interruptionBegan = StreamController<void>.broadcast();
  AudioSession? _session;
  StreamSubscription<void>? _noisySub;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  bool _disposed = false;

  @override
  Stream<void> get becomingNoisy => _becomingNoisy.stream;

  @override
  Stream<void> get interruptionBegan => _interruptionBegan.stream;

  @override
  Future<void> configureForSpeech() async {
    if (_disposed) return;
    try {
      final session = _session ??= await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      _noisySub ??= session.becomingNoisyEventStream.listen((_) {
        if (!_disposed) _becomingNoisy.add(null);
      });
      _interruptionSub ??= session.interruptionEventStream.listen((event) {
        if (!_disposed && event.begin) _interruptionBegan.add(null);
      });
    } catch (e) {
      debugPrint('[read_aloud_audio_session] configure failed: $e');
    }
  }

  @override
  Future<void> setActive(bool active) async {
    if (_disposed) return;
    try {
      final session = _session ??= await AudioSession.instance;
      await session.setActive(active);
    } catch (e) {
      debugPrint('[read_aloud_audio_session] setActive($active) failed: $e');
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_noisySub?.cancel());
    unawaited(_interruptionSub?.cancel());
    unawaited(_becomingNoisy.close());
    unawaited(_interruptionBegan.close());
  }
}

class _NoopReadAloudAudioSession implements ReadAloudAudioSession {
  const _NoopReadAloudAudioSession();

  @override
  Future<void> configureForSpeech() async {}

  @override
  Future<void> setActive(bool active) async {}

  @override
  Stream<void> get becomingNoisy => const Stream.empty();

  @override
  Stream<void> get interruptionBegan => const Stream.empty();

  @override
  void dispose() {}
}

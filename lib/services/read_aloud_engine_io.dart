import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_tts/flutter_tts.dart';
import 'package:quark/services/read_aloud_engine.dart';
import 'package:quark/utils/read_aloud_config.dart';

/// Native [ReadAloudEngine]: `flutter_tts` on iOS and Android; unsupported on
/// Linux and desktop platforms where Quark hides the Read Aloud button (#4912).
ReadAloudEngine createReadAloudEngine() {
  if (Platform.isIOS || Platform.isAndroid) {
    return FlutterTtsReadAloudEngine();
  }
  return _UnsupportedReadAloudEngine();
}

/// On-device iOS (`AVSpeechSynthesizer`) and Android (`TextToSpeech`) engine
/// backed by `flutter_tts` (MIT).
class FlutterTtsReadAloudEngine implements ReadAloudEngine {
  /// Creates an engine wrapping [tts] (or a fresh [FlutterTts] instance).
  FlutterTtsReadAloudEngine({FlutterTts? tts}) : _tts = tts ?? FlutterTts() {
    _tts.setProgressHandler((text, start, end, word) {
      if (_disposed || !_speaking) return;
      if (end > start) {
        _wordBoundaries.add(ReadAloudWordBoundary(start: start, end: end));
      }
    });
    _tts.setCompletionHandler(() {
      if (_disposed || !_speaking) return;
      _speaking = false;
      _completions.add(null);
    });
    _tts.setCancelHandler(() {
      _speaking = false;
    });
    _tts.setErrorHandler((dynamic message) {
      if (_disposed || !_speaking) return;
      _speaking = false;
      _errors.add(Exception('TTS synthesis error: $message'));
    });
  }

  final FlutterTts _tts;
  final _wordBoundaries = StreamController<ReadAloudWordBoundary>.broadcast();
  final _completions = StreamController<void>.broadcast();
  final _errors = StreamController<Object>.broadcast();
  bool _configured = false;
  bool _speaking = false;
  bool _disposed = false;
  String? _lastVoiceId;
  double? _lastSpeed;

  @override
  bool get isSupported => true;

  @override
  Stream<ReadAloudWordBoundary> get wordBoundaries => _wordBoundaries.stream;

  @override
  Stream<void> get completions => _completions.stream;

  @override
  Stream<Object> get errors => _errors.stream;

  Future<void> _ensureConfigured() async {
    if (_configured || _disposed) return;
    _configured = true;
    await _tts.awaitSpeakCompletion(false);
    if (Platform.isIOS) {
      await _tts.setSharedInstance(true);
      await _tts.setIosAudioCategory(IosTextToSpeechAudioCategory.playback, [
        IosTextToSpeechAudioCategoryOptions.allowBluetooth,
        IosTextToSpeechAudioCategoryOptions.allowBluetoothA2DP,
        IosTextToSpeechAudioCategoryOptions.defaultToSpeaker,
      ], IosTextToSpeechAudioMode.spokenAudio);
    }
  }

  @override
  Future<List<ReadAloudVoice>> getLocalVoices() async {
    if (_disposed) return const [];
    await _ensureConfigured();
    final dynamic raw = await _tts.getVoices;
    if (raw is! List) return const [];
    return ReadAloudVoiceSelection.parsePlatformVoices(
      raw,
      isAndroid: Platform.isAndroid,
    );
  }

  @override
  Future<void> speak(
    String text, {
    required double speed,
    ReadAloudVoice? voice,
  }) async {
    if (_disposed) return;
    await _ensureConfigured();
    _speaking = false;
    await _tts.stop();
    if (_disposed) return;

    final clampedSpeed = ReadAloudConfig.clampSpeed(speed);
    if (_lastSpeed != clampedSpeed) {
      final platformRate = Platform.isIOS
          ? ReadAloudConfig.iosSpeechRateFor(clampedSpeed)
          : clampedSpeed;
      await _tts.setSpeechRate(platformRate);
      _lastSpeed = clampedSpeed;
    }

    if (voice != null && voice.id != _lastVoiceId) {
      final params = voice.platformParams;
      if (params != null && params.isNotEmpty) {
        await _tts.setVoice(params);
        _lastVoiceId = voice.id;
      } else if (voice.locale.isNotEmpty) {
        await _tts.setLanguage(voice.locale);
        _lastVoiceId = voice.id;
      }
    }

    if (_disposed) return;
    _speaking = true;
    await _tts.speak(text);
  }

  @override
  Future<void> stop() async {
    _speaking = false;
    if (_disposed) return;
    await _tts.stop();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _speaking = false;
    unawaited(_tts.stop());
    unawaited(_wordBoundaries.close());
    unawaited(_completions.close());
    unawaited(_errors.close());
  }
}

class _UnsupportedReadAloudEngine implements ReadAloudEngine {
  @override
  bool get isSupported => false;

  @override
  Future<List<ReadAloudVoice>> getLocalVoices() async => const [];

  @override
  Future<void> speak(
    String text, {
    required double speed,
    ReadAloudVoice? voice,
  }) async {}

  @override
  Future<void> stop() async {}

  @override
  Stream<ReadAloudWordBoundary> get wordBoundaries => const Stream.empty();

  @override
  Stream<void> get completions => const Stream.empty();

  @override
  Stream<Object> get errors => const Stream.empty();

  @override
  void dispose() {}
}

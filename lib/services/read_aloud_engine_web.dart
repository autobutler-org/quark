// cspell:ignore voiceschanged onboundary onend onerror localService
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:quark/services/read_aloud_engine.dart';
import 'package:quark/utils/read_aloud_config.dart';
import 'package:web/web.dart' as web;

/// Web [ReadAloudEngine]: calls `window.speechSynthesis` directly through
/// `package:web` and allows only `localService == true` voices so book text
/// never leaves the browser (#4912).
ReadAloudEngine createReadAloudEngine() => WebReadAloudEngine();

/// Browser implementation of [ReadAloudEngine] using `window.speechSynthesis`
/// strictly restricted to `SpeechSynthesisVoice.localService == true`.
class WebReadAloudEngine implements ReadAloudEngine {
  /// Creates a browser read-aloud engine.
  WebReadAloudEngine();

  final _wordBoundaries = StreamController<ReadAloudWordBoundary>.broadcast();
  final _completions = StreamController<void>.broadcast();
  final _errors = StreamController<Object>.broadcast();
  final Map<String, web.SpeechSynthesisVoice> _voiceIndex = {};
  int _utteranceGeneration = 0;
  bool _disposed = false;

  web.SpeechSynthesis? get _synth {
    final hasSynth = web.window.hasProperty('speechSynthesis'.toJS).toDart;
    if (!hasSynth) return null;
    return web.window.speechSynthesis;
  }

  @override
  bool get isSupported => _synth != null;

  @override
  Stream<ReadAloudWordBoundary> get wordBoundaries => _wordBoundaries.stream;

  @override
  Stream<void> get completions => _completions.stream;

  @override
  Stream<Object> get errors => _errors.stream;

  List<ReadAloudVoice> _collectLocalVoices(web.SpeechSynthesis synth) {
    final raw = synth.getVoices().toDart;
    _voiceIndex.clear();
    final voices = <ReadAloudVoice>[];
    for (final v in raw) {
      // Strictly reject cloud/remote voices (Chrome "Google ...", Edge Online).
      if (!v.localService) continue;
      final id = v.voiceURI.isNotEmpty ? v.voiceURI : '${v.lang}::${v.name}';
      _voiceIndex[id] = v;
      final lower = v.name.toLowerCase();
      final isEnhanced =
          lower.contains('enhanced') || lower.contains('premium');
      voices.add(
        ReadAloudVoice(
          id: id,
          name: v.name,
          locale: v.lang,
          isEnhanced: isEnhanced,
          quality: isEnhanced ? 400 : 300,
        ),
      );
    }
    return ReadAloudVoiceSelection.sortByQuality(voices);
  }

  @override
  Future<List<ReadAloudVoice>> getLocalVoices() async {
    final synth = _synth;
    if (_disposed || synth == null) return const [];
    final immediate = _collectLocalVoices(synth);
    if (immediate.isNotEmpty) return immediate;

    // Chrome populates getVoices() asynchronously on first call and fires
    // `voiceschanged`. Wait briefly once so local voices are discovered.
    final completer = Completer<void>();
    final listener = ((web.Event _) {
      if (!completer.isCompleted) completer.complete();
    }).toJS;
    synth.addEventListener('voiceschanged', listener);
    try {
      await completer.future.timeout(
        const Duration(milliseconds: 500),
        onTimeout: () {},
      );
    } finally {
      synth.removeEventListener('voiceschanged', listener);
    }
    if (_disposed) return const [];
    return _collectLocalVoices(synth);
  }

  @override
  Future<void> speak(
    String text, {
    required double speed,
    ReadAloudVoice? voice,
  }) async {
    final synth = _synth;
    if (_disposed || synth == null) return;
    final gen = ++_utteranceGeneration;
    synth.cancel();

    // Ensure the local voice map is populated before speaking so we never hand
    // an utterance to a browser default cloud voice.
    if (_voiceIndex.isEmpty) {
      _collectLocalVoices(synth);
    }
    final webVoice = voice != null ? _voiceIndex[voice.id] : null;
    if (voice != null && webVoice == null) {
      _errors.add(StateError('Selected local voice is no longer available'));
      return;
    }

    final utterance = web.SpeechSynthesisUtterance(text)
      ..rate = ReadAloudConfig.clampSpeed(speed);
    if (webVoice != null) {
      utterance.voice = webVoice;
      if (webVoice.lang.isNotEmpty) utterance.lang = webVoice.lang;
    } else if (_voiceIndex.isNotEmpty) {
      // Pin to a known local voice so Chrome/Edge never defaults to a cloud one.
      final firstLocal = _voiceIndex.values.first;
      utterance.voice = firstLocal;
      if (firstLocal.lang.isNotEmpty) utterance.lang = firstLocal.lang;
    }

    utterance.onboundary = ((web.SpeechSynthesisEvent event) {
      if (_disposed || gen != _utteranceGeneration) return;
      if (event.name.isNotEmpty && event.name != 'word') return;
      final start = event.charIndex;
      final len = event.charLength > 0
          ? event.charLength
          : ReadAloudVoiceSelection.fallbackWordLengthAt(text, start);
      if (len > 0) {
        _wordBoundaries.add(
          ReadAloudWordBoundary(start: start, end: start + len),
        );
      }
    }).toJS;

    utterance.onend = ((web.Event _) {
      if (_disposed || gen != _utteranceGeneration) return;
      _completions.add(null);
    }).toJS;

    utterance.onerror = ((web.SpeechSynthesisErrorEvent event) {
      if (_disposed || gen != _utteranceGeneration) return;
      final code = event.error;
      if (code == 'canceled' || code == 'interrupted') return;
      _errors.add(Exception('Web speech error: $code'));
    }).toJS;

    synth.speak(utterance);
  }

  @override
  Future<void> stop() async {
    _utteranceGeneration++;
    _synth?.cancel();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _utteranceGeneration++;
    _synth?.cancel();
    unawaited(_wordBoundaries.close());
    unawaited(_completions.close());
    unawaited(_errors.close());
  }
}

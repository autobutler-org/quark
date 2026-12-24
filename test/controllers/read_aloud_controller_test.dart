import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/read_aloud_controller.dart';
import 'package:quark/services/read_aloud_audio_session.dart';
import 'package:quark/services/read_aloud_engine.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

class _FakeReadAloudEngine implements ReadAloudEngine {
  _FakeReadAloudEngine({this.supported = true, this.voices = const []});

  final bool supported;
  List<ReadAloudVoice> voices;
  final List<({String text, double speed, ReadAloudVoice? voice})> spoken = [];
  int stopCount = 0;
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

  void emitWord(int start, int end) =>
      _words.add(ReadAloudWordBoundary(start: start, end: end));

  void emitComplete() => _completions.add(null);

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

class _FakeAudioSession implements ReadAloudAudioSession {
  int configureCount = 0;
  final List<bool> activeHistory = [];
  bool disposed = false;
  final _noisy = StreamController<void>.broadcast();
  final _interruption = StreamController<void>.broadcast();

  @override
  Future<void> configureForSpeech() async => configureCount++;

  @override
  Future<void> setActive(bool active) async => activeHistory.add(active);

  void emitNoisy() => _noisy.add(null);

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

void main() {
  const englishVoice = ReadAloudVoice(
    id: 'en-samantha',
    name: 'Samantha',
    locale: 'en-US',
    isEnhanced: true,
    quality: 400,
  );
  const britishVoice = ReadAloudVoice(
    id: 'en-daniel',
    name: 'Daniel',
    locale: 'en-GB',
    quality: 300,
  );

  QuarkDocumentParagraph para(String text) =>
      QuarkDocumentParagraph(runs: [QuarkDocumentRun(text: text)]);

  Future<void> flushEvents() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  group('ReadAloudController', () {
    test(
      'hides availability on unsupported platforms and web with zero voices',
      () async {
        final linuxEngine = _FakeReadAloudEngine(supported: false);
        final linux = ReadAloudController(
          chapterCount: () => 1,
          blocksOf: (_) => [para('Hello.')],
          chapterError: (_) => null,
          bookLanguage: () => 'en',
          currentStartLocator: () => const BookLocator(chapter: 0),
          onRequestChapter: (_) {},
          onFollowLocator: (_) {},
          onSaveLocator: (_, {flushNow = false}) {},
          createEngine: () => linuxEngine,
          createAudioSession: _FakeAudioSession.new,
          pauseMusic: () {},
          musicPlaybackListenable: ValueNotifier<bool>(false),
          isMusicPlaying: () => false,
          loadSpeed: () => 1.0,
          saveSpeed: (_) async {},
          loadVoiceId: (_) => null,
          saveVoiceId: (_, _) async {},
          deviceLocale: () => 'en-US',
          isWeb: false,
          sentencePauseScaleFloor: Duration.zero,
        );
        expect(linux.isAvailable, isFalse);
        linux.dispose();

        final webEngine = _FakeReadAloudEngine(
          supported: true,
          voices: const [],
        );
        final web = ReadAloudController(
          chapterCount: () => 1,
          blocksOf: (_) => [para('Hello.')],
          chapterError: (_) => null,
          bookLanguage: () => 'en',
          currentStartLocator: () => const BookLocator(chapter: 0),
          onRequestChapter: (_) {},
          onFollowLocator: (_) {},
          onSaveLocator: (_, {flushNow = false}) {},
          createEngine: () => webEngine,
          createAudioSession: _FakeAudioSession.new,
          pauseMusic: () {},
          musicPlaybackListenable: ValueNotifier<bool>(false),
          isMusicPlaying: () => false,
          loadSpeed: () => 1.0,
          saveSpeed: (_) async {},
          loadVoiceId: (_) => null,
          saveVoiceId: (_, _) async {},
          deviceLocale: () => 'en-US',
          isWeb: true,
          sentencePauseScaleFloor: Duration.zero,
        );
        await web.initialize();
        expect(web.isAvailable, isFalse);
        web.dispose();
      },
    );

    test(
      'tracks sentence and word highlights, advances across chapters, and stops cleanly',
      () async {
        final engine = _FakeReadAloudEngine(
          voices: const [englishVoice, britishVoice],
        );
        final session = _FakeAudioSession();
        final chapters = <int, List<QuarkDocumentBlock>>{
          0: [para('Call me Ishmael. Some years ago.')],
          1: [para('Chapter two begins.')],
        };
        final followed = <BookLocator>[];
        final saved = <(BookLocator, bool)>[];
        final announcements = <String>[];
        final wakelockStates = <bool>[];
        var musicPaused = 0;
        var autoAdvanceStopped = 0;
        var reachedEnd = 0;

        final controller = ReadAloudController(
          chapterCount: () => 2,
          blocksOf: (c) => chapters[c],
          chapterError: (_) => null,
          bookLanguage: () => 'en-US',
          currentStartLocator: () => const BookLocator(chapter: 0),
          onRequestChapter: (_) {},
          onFollowLocator: followed.add,
          onSaveLocator: (loc, {flushNow = false}) =>
              saved.add((loc, flushNow)),
          onStopAutoAdvance: () => autoAdvanceStopped++,
          onWakelockChanged: wakelockStates.add,
          onAnnounce: announcements.add,
          onReachedEnd: () => reachedEnd++,
          createEngine: () => engine,
          createAudioSession: () => session,
          pauseMusic: () => musicPaused++,
          musicPlaybackListenable: ValueNotifier<bool>(false),
          isMusicPlaying: () => false,
          loadSpeed: () => 1.0,
          saveSpeed: (_) async {},
          loadVoiceId: (_) => null,
          saveVoiceId: (_, _) async {},
          deviceLocale: () => 'en-US',
          isWeb: false,
          sentencePauseScaleFloor: Duration.zero,
        );

        await controller.start();
        expect(controller.isPlaying, isTrue);
        expect(musicPaused, 1);
        expect(autoAdvanceStopped, 1);
        expect(announcements, ['Reading aloud']);
        expect(wakelockStates.last, isTrue);
        expect(engine.spoken.single.text, 'Call me Ishmael.');
        expect(engine.spoken.single.voice?.id, 'en-samantha');

        // Sentence highlight starts immediately with wordRange == null (fallback).
        expect(controller.highlight.value?.sentenceRange?.start.offset, 0);
        expect(controller.highlight.value?.sentenceRange?.end.offset, 16);
        expect(controller.highlight.value?.wordRange, isNull);

        // Word boundary updates wordRange without extra announcements.
        engine.emitWord(8, 15);
        await flushEvents();
        expect(controller.highlight.value?.wordRange?.start.offset, 8);
        expect(controller.highlight.value?.wordRange?.end.offset, 15);
        expect(announcements, hasLength(1));

        // Complete sentence 1 -> moves to sentence 2.
        engine.emitComplete();
        await flushEvents();
        expect(engine.spoken.last.text, 'Some years ago.');

        // Complete sentence 2 -> moves into chapter 1.
        engine.emitComplete();
        await flushEvents();
        expect(engine.spoken.last.text, 'Chapter two begins.');

        // Complete final chapter -> stops cleanly and calls onReachedEnd.
        engine.emitComplete();
        await flushEvents();
        expect(controller.active, isFalse);
        expect(controller.highlight.value, isNull);
        expect(reachedEnd, 1);
        expect(wakelockStates.last, isFalse);
        expect(saved.last.$2, isTrue);

        controller.dispose();
        expect(engine.disposed, isTrue);
        expect(session.disposed, isTrue);
      },
    );

    test(
      'pauses on headphone unplug, OS interruption, music start, and manual navigation',
      () async {
        final engine = _FakeReadAloudEngine(voices: const [englishVoice]);
        final session = _FakeAudioSession();
        final musicPlaying = ValueNotifier<bool>(false);

        final controller = ReadAloudController(
          chapterCount: () => 1,
          blocksOf: (_) => [para('First sentence. Second sentence.')],
          chapterError: (_) => null,
          bookLanguage: () => 'en',
          currentStartLocator: () => const BookLocator(chapter: 0),
          onRequestChapter: (_) {},
          onFollowLocator: (_) {},
          onSaveLocator: (_, {flushNow = false}) {},
          createEngine: () => engine,
          createAudioSession: () => session,
          pauseMusic: () => musicPlaying.value = false,
          musicPlaybackListenable: musicPlaying,
          isMusicPlaying: () => musicPlaying.value,
          loadSpeed: () => 1.0,
          saveSpeed: (_) async {},
          loadVoiceId: (_) => null,
          saveVoiceId: (_, _) async {},
          deviceLocale: () => 'en-US',
          isWeb: false,
          sentencePauseScaleFloor: Duration.zero,
        );

        await controller.start();
        session.emitNoisy();
        await flushEvents();
        expect(controller.isPaused, isTrue);

        await controller.resume();
        expect(controller.isPlaying, isTrue);
        session.emitInterruption();
        await flushEvents();
        expect(controller.isPaused, isTrue);

        await controller.resume();
        musicPlaying.value = true;
        await flushEvents();
        expect(controller.isPaused, isTrue);

        await controller.resume();
        controller.onManualNavigation();
        await flushEvents();
        expect(controller.isPaused, isTrue);

        controller.dispose();
      },
    );

    test(
      'sleep timer finishes current sentence and End of chapter stops at chapter boundary',
      () async {
        final engine = _FakeReadAloudEngine(voices: const [englishVoice]);
        var now = DateTime(2026, 12, 24, 21, 0, 0);

        final controller = ReadAloudController(
          chapterCount: () => 2,
          blocksOf: (c) =>
              c == 0 ? [para('One. Two.')] : [para('Next chapter.')],
          chapterError: (_) => null,
          bookLanguage: () => 'en',
          currentStartLocator: () => const BookLocator(chapter: 0),
          onRequestChapter: (_) {},
          onFollowLocator: (_) {},
          onSaveLocator: (_, {flushNow = false}) {},
          createEngine: () => engine,
          createAudioSession: _FakeAudioSession.new,
          pauseMusic: () {},
          musicPlaybackListenable: ValueNotifier<bool>(false),
          isMusicPlaying: () => false,
          loadSpeed: () => 1.0,
          saveSpeed: (_) async {},
          loadVoiceId: (_) => null,
          saveVoiceId: (_, _) async {},
          deviceLocale: () => 'en-US',
          clock: () => now,
          isWeb: false,
          sentencePauseScaleFloor: Duration.zero,
        );

        await controller.start();
        controller.setSleepAtChapterEnd();
        expect(controller.sleepAtChapterEnd, isTrue);

        engine.emitComplete(); // finishes "One." -> moves to "Two."
        await flushEvents();
        expect(controller.isPlaying, isTrue);
        expect(engine.spoken.last.text, 'Two.');

        engine.emitComplete(); // finishes "Two." at chapter 0 end -> pauses!
        await flushEvents();
        expect(controller.isPaused, isTrue);
        expect(controller.sleepAtChapterEnd, isFalse);

        // Timed sleep timer: expires mid-sentence, waits for sentence end.
        await controller.resume();
        controller.setSleepAfter(const Duration(seconds: 1));
        now = now.add(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        // Still playing until the current sentence finishes.
        expect(controller.isPlaying, isTrue);
        engine.emitComplete();
        await flushEvents();
        expect(controller.isPaused, isTrue);

        controller.dispose();
      },
    );

    test(
      'changing speed restarts current sentence and persists preference',
      () async {
        final engine = _FakeReadAloudEngine(voices: const [englishVoice]);
        double? savedSpeed;

        final controller = ReadAloudController(
          chapterCount: () => 1,
          blocksOf: (_) => [para('Speed test sentence.')],
          chapterError: (_) => null,
          bookLanguage: () => 'en',
          currentStartLocator: () => const BookLocator(chapter: 0),
          onRequestChapter: (_) {},
          onFollowLocator: (_) {},
          onSaveLocator: (_, {flushNow = false}) {},
          createEngine: () => engine,
          createAudioSession: _FakeAudioSession.new,
          pauseMusic: () {},
          musicPlaybackListenable: ValueNotifier<bool>(false),
          isMusicPlaying: () => false,
          loadSpeed: () => 1.0,
          saveSpeed: (s) async => savedSpeed = s,
          loadVoiceId: (_) => null,
          saveVoiceId: (_, _) async {},
          deviceLocale: () => 'en-US',
          isWeb: false,
          sentencePauseScaleFloor: Duration.zero,
        );

        await controller.start();
        await controller.setSpeed(1.5);
        expect(savedSpeed, 1.5);
        expect(engine.spoken.last.speed, 1.5);
        expect(engine.spoken.last.text, 'Speed test sentence.');

        controller.dispose();
      },
    );

    test(
      'pauses with offline retry error when next chapter fails to load',
      () async {
        final engine = _FakeReadAloudEngine(voices: const [englishVoice]);
        final chapters = <int, List<QuarkDocumentBlock>?>{
          0: [para('Last line of chapter zero.')],
          1: null,
        };
        Object? ch1Error = Exception('offline');
        var retried = false;

        final controller = ReadAloudController(
          chapterCount: () => 2,
          blocksOf: (c) => chapters[c],
          chapterError: (c) => c == 1 ? ch1Error : null,
          bookLanguage: () => 'en',
          currentStartLocator: () => const BookLocator(chapter: 0),
          onRequestChapter: (_) {},
          onRetryChapter: (c) {
            retried = true;
            ch1Error = null;
            chapters[1] = [para('Chapter one recovered.')];
          },
          onFollowLocator: (_) {},
          onSaveLocator: (_, {flushNow = false}) {},
          createEngine: () => engine,
          createAudioSession: _FakeAudioSession.new,
          pauseMusic: () {},
          musicPlaybackListenable: ValueNotifier<bool>(false),
          isMusicPlaying: () => false,
          loadSpeed: () => 1.0,
          saveSpeed: (_) async {},
          loadVoiceId: (_) => null,
          saveVoiceId: (_, _) async {},
          deviceLocale: () => 'en-US',
          isWeb: false,
          sentencePauseScaleFloor: Duration.zero,
        );

        await controller.start();
        engine.emitComplete();
        await flushEvents();

        expect(controller.isPaused, isTrue);
        expect(controller.error, Errors.readAloudOfflineChapter);
        expect(controller.canRetryChapter, isTrue);

        await controller.retryChapter();
        await flushEvents();
        expect(retried, isTrue);
        expect(controller.isPlaying, isTrue);
        expect(controller.error, isNull);
        expect(engine.spoken.last.text, 'Chapter one recovered.');

        controller.dispose();
      },
    );

    test(
      'shows plain offline-voice notice when zero local voices exist on mobile',
      () async {
        final engine = _FakeReadAloudEngine(supported: true, voices: const []);

        final controller = ReadAloudController(
          chapterCount: () => 1,
          blocksOf: (_) => [para('Hello.')],
          chapterError: (_) => null,
          bookLanguage: () => 'en',
          currentStartLocator: () => const BookLocator(chapter: 0),
          onRequestChapter: (_) {},
          onFollowLocator: (_) {},
          onSaveLocator: (_, {flushNow = false}) {},
          createEngine: () => engine,
          createAudioSession: _FakeAudioSession.new,
          pauseMusic: () {},
          musicPlaybackListenable: ValueNotifier<bool>(false),
          isMusicPlaying: () => false,
          loadSpeed: () => 1.0,
          saveSpeed: (_) async {},
          loadVoiceId: (_) => null,
          saveVoiceId: (_, _) async {},
          deviceLocale: () => 'en-US',
          isWeb: false,
          sentencePauseScaleFloor: Duration.zero,
        );

        await controller.start();
        expect(controller.isPaused, isTrue);
        expect(controller.error, Errors.readAloudNoOfflineVoice());
        expect(engine.spoken, isEmpty);

        controller.dispose();
      },
    );
  });
}

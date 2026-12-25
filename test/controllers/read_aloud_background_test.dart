import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/read_aloud_controller.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/read_aloud_audio_session.dart';
import 'package:quark/services/read_aloud_engine.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const voice = ReadAloudVoice(id: 'en', name: 'Samantha', locale: 'en-US');

  late _Engine engine;
  late _SystemSession system;
  late List<BookLocator> followed;
  late List<(BookLocator, bool)> saved;

  QuarkDocumentParagraph para(String text) =>
      QuarkDocumentParagraph(runs: [QuarkDocumentRun(text: text)]);

  Future<void> settle() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  ReadAloudController build({bool isWeb = false, bool described = true}) {
    final chapters = [
      [para('One. Two.')],
      [para('Three.')],
    ];
    return ReadAloudController(
      chapterCount: () => chapters.length,
      blocksOf: (chapter) => chapters[chapter],
      chapterError: (_) => null,
      bookLanguage: () => 'en',
      currentStartLocator: () => const BookLocator(chapter: 0),
      onRequestChapter: (_) {},
      onFollowLocator: followed.add,
      onSaveLocator: (locator, {flushNow = false}) =>
          saved.add((locator, flushNow)),
      nowReading: described
          ? (chapter) => MediaSessionItem(
              id: 'moby',
              title: 'Moby-Dick',
              artist: 'Herman Melville',
              album: 'Chapter ${chapter + 1}',
              coverPath: 'Books/moby.epub',
            )
          : null,
      mediaSession: system,
      createEngine: () => engine,
      createAudioSession: _AudioSession.new,
      pauseMusic: () {},
      musicPlaybackListenable: ValueNotifier<bool>(false),
      isMusicPlaying: () => false,
      loadSpeed: () => 1.0,
      saveSpeed: (_) async {},
      loadVoiceId: (_) => null,
      saveVoiceId: (_, _) async {},
      deviceLocale: () => 'en-US',
      isWeb: isWeb,
      sentencePauseScaleFloor: Duration.zero,
    );
  }

  setUp(() {
    engine = _Engine([voice]);
    system = _SystemSession();
    followed = [];
    saved = [];
  });

  test('shows the book, its chapter and play or pause to the system', () async {
    final controller = build();
    expect(system.updates, 0);

    await controller.start();
    expect(system.item?.title, 'Moby-Dick');
    expect(system.item?.artist, 'Herman Melville');
    expect(system.item?.album, 'Chapter 1');
    expect(system.item?.coverPath, 'Books/moby.epub');
    expect(system.playing, isTrue);

    // A sentence within the chapter is no news for the system.
    final reports = system.updates;
    engine.complete();
    await settle();
    expect(engine.spoken.last, 'Two.');
    expect(system.updates, reports);

    engine.complete();
    await settle();
    expect(engine.spoken.last, 'Three.');
    expect(system.item?.album, 'Chapter 2');

    await controller.pause();
    expect(system.playing, isFalse);

    await controller.stop();
    expect(system.cleared, isTrue);
    controller.dispose();
  });

  test('the system controls pause, play and step by a sentence', () async {
    final controller = build();
    await controller.start();
    final actions = system.actions!;

    actions.pause();
    await settle();
    expect(controller.isPaused, isTrue);

    actions.play();
    await settle();
    expect(controller.isPlaying, isTrue);
    expect(engine.spoken.last, 'One.');

    actions.next();
    await settle();
    expect(engine.spoken.last, 'Two.');

    actions.previous();
    await settle();
    expect(engine.spoken.last, 'One.');

    actions.seekForward();
    await settle();
    expect(engine.spoken.last, 'Two.');

    actions.seekBackward();
    await settle();
    expect(engine.spoken.last, 'One.');
    controller.dispose();
  });

  test('reads on behind a locked screen without moving the page, and '
      'catches the page up when the app comes back', () async {
    final controller = build();
    await controller.start();
    expect(followed, hasLength(1));

    controller.onAppLifecycleStateChanged(AppLifecycleState.inactive);
    controller.onAppLifecycleStateChanged(AppLifecycleState.hidden);
    controller.onAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(saved.last.$2, isTrue);
    expect(controller.isPlaying, isTrue);

    engine.complete();
    await settle();
    engine.complete();
    await settle();
    expect(engine.spoken.last, 'Three.');
    expect(followed, hasLength(1));
    expect(saved.last.$1.chapter, 0);

    controller.onAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(followed, hasLength(1));
    controller.onAppLifecycleStateChanged(AppLifecycleState.inactive);
    controller.onAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(followed, hasLength(2));
    expect(followed.last, const BookLocator(chapter: 1));
    controller.dispose();
  });

  test('a glance at the app switcher does not jump the page', () async {
    final controller = build();
    await controller.start();
    controller.onAppLifecycleStateChanged(AppLifecycleState.inactive);
    controller.onAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(followed, hasLength(1));
    controller.dispose();
  });

  test('leaving the reader takes the book off the system controls', () async {
    final controller = build();
    await controller.start();
    controller.dispose();
    expect(system.cleared, isTrue);
  });

  test('reports nothing in a browser, or with no book described', () async {
    for (final controller in [build(isWeb: true), build(described: false)]) {
      await controller.start();
      expect(controller.isPlaying, isTrue);
      expect(system.actions, isNull);
      expect(system.updates, 0);
      controller.dispose();
    }
  });
}

class _Engine implements ReadAloudEngine {
  _Engine(this.voices);

  final List<ReadAloudVoice> voices;
  final spoken = <String>[];
  final _completions = StreamController<void>.broadcast();

  void complete() => _completions.add(null);

  @override
  bool get isSupported => true;

  @override
  Future<List<ReadAloudVoice>> getLocalVoices() async => voices;

  @override
  Future<void> speak(
    String text, {
    required double speed,
    ReadAloudVoice? voice,
  }) async => spoken.add(text);

  @override
  Future<void> stop() async {}

  @override
  Stream<ReadAloudWordBoundary> get wordBoundaries => const Stream.empty();

  @override
  Stream<void> get completions => _completions.stream;

  @override
  Stream<Object> get errors => const Stream.empty();

  @override
  void dispose() => unawaited(_completions.close());
}

class _AudioSession implements ReadAloudAudioSession {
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

/// Records what Read Aloud tells the system's now-playing session.
class _SystemSession implements MediaSession {
  MediaSessionActions? actions;
  MediaSessionItem? item;
  bool playing = false;
  bool cleared = false;
  int updates = 0;

  @override
  void bind(MediaSessionActions actions) => this.actions = actions;

  @override
  void update({
    required MediaSessionItem item,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  }) {
    this.item = item;
    this.playing = playing;
    cleared = false;
    updates++;
  }

  @override
  void clear() {
    item = null;
    playing = false;
    cleared = true;
  }
}

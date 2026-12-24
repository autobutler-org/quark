// cspell:ignore moby Moby Ishmael
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/controllers/read_aloud_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_search_page.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/read_aloud_audio_session.dart';
import 'package:quark/services/read_aloud_engine.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

class _FakeEngine implements ReadAloudEngine {
  _FakeEngine({this.supported = true, this.voices = const []});

  final bool supported;
  final List<ReadAloudVoice> voices;
  final List<String> spoken = [];
  int stopCount = 0;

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
  }) async => spoken.add(text);

  @override
  Future<void> stop() async => stopCount++;

  @override
  Stream<ReadAloudWordBoundary> get wordBoundaries => _words.stream;

  @override
  Stream<void> get completions => _completions.stream;

  @override
  Stream<Object> get errors => _errors.stream;

  @override
  void dispose() {
    unawaited(_words.close());
    unawaited(_completions.close());
    unawaited(_errors.close());
  }
}

class _FakeSession implements ReadAloudAudioSession {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  const voice = ReadAloudVoice(
    id: 'samantha',
    name: 'Samantha',
    locale: 'en-US',
    isEnhanced: true,
    quality: 400,
  );

  List<QuarkDocumentBlock> chapterBlocks(int index) => [
    QuarkDocumentHeading(
      level: 1,
      runs: [QuarkDocumentRun(text: 'Chapter ${index + 1}')],
      characters: 9,
    ),
    const QuarkDocumentParagraph(
      runs: [QuarkDocumentRun(text: 'Call me Ishmael. Some years ago.')],
      characters: 32,
    ),
  ];

  Future<
    ({
      GoRouter router,
      BookReaderController reader,
      ReadAloudController readAloud,
      _FakeEngine engine,
    })
  >
  pumpReader(
    WidgetTester tester, {
    required bool supported,
    List<ReadAloudVoice> voices = const [voice],
  }) async {
    setViewport(tester, const Size(1280, 800));
    const path = 'books/moby-dick.epub';
    final reachable = StreamController<void>.broadcast();
    addTearDown(reachable.close);
    final engine = _FakeEngine(supported: supported, voices: voices);

    final reader = BookReaderController(
      path: path,
      onReachable: reachable.stream,
      loadDeviceName: () async => 'Test Phone',
      loadDeviceId: () async => 'test-device',
      loadLocalPlace: (_, {serial}) async => null,
      saveLocalPlace: (_, _, {serial}) async {},
      deleteLocalPlace: (_, {serial}) async {},
      loadManifest: (_, {serial}) async => const BookManifest(
        title: 'Moby-Dick',
        language: 'en-US',
        chapterSizes: [100],
      ),
      loadChapter: (_, index, {serial}) async => chapterBlocks(index),
      searchBook: (_, _, {serial, cursor}) async =>
          const BookSearchPage(hits: []),
      loadReadingState: (_, {serial}) async => const ReadingState(),
      saveReadingState:
          (
            _, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => ReadingState(
            locator: locator,
            progress: progress,
            deviceName: deviceName ?? '',
          ),
      loadReaderSettings: () => null,
      keepScreenOn: (_) {},
      saveReaderSettings: (_) async {},
      loadReaderTipsSeen: () => true,
      saveReaderTipsSeen: (_) async {},
      listBooks: (_, _) async => const [],
      loadFont: (_, {regularOnly = false}) async {},
      listAnnotations: (_, {serial}) async => const [],
      saveAnnotation: (a) async => a,
      deleteAnnotation: (_) async {},
      listFiles: (_) async => const <FileNode>[],
      uploadBytes:
          (_, name, _, {serial, overwrite = false, keepBoth = false}) async => [
            name,
          ],
      generateId: () => 'id-1',
      annotationRetryDelay: Duration.zero,
      setFinished: (_, {required finished}) async {},
      setOrientations: (_) async {},
    );
    addTearDown(reader.dispose);

    final readAloud = ReadAloudController(
      chapterCount: () => reader.chapterCount,
      blocksOf: reader.blocksOf,
      chapterError: reader.chapterError,
      bookLanguage: () => reader.bookLanguage,
      currentStartLocator: () =>
          reader.visibleRange?.start ?? reader.currentLocator,
      onRequestChapter: (c) => reader.keepChapters(c, c),
      onFollowLocator: (loc) =>
          reader.view.ensureLocatorVisible(loc, reducedMotion: true),
      onSaveLocator: (loc, {flushNow = false}) =>
          reader.saveReadAloudPosition(loc, flushNow: flushNow),
      onStopAutoAdvance: reader.stopAutoAdvance,
      onWakelockChanged: reader.setReadAloudAwake,
      createEngine: () => engine,
      createAudioSession: _FakeSession.new,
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
    addTearDown(readAloud.dispose);

    final router = GoRouter(
      initialLocation: AppRoutes.bookReaderPath(path, from: AppRoutes.books),
      routes: [
        GoRoute(
          path: AppRoutes.books,
          builder: (_, _) => const Scaffold(body: Text('books page')),
        ),
        GoRoute(
          path: '${AppRoutes.bookReader}/:path(.*)',
          builder: (_, state) => BookReaderPage(
            filePath: state.pathParameters['path'] ?? '',
            controller: reader,
            readAloudController: readAloud,
            openExternal: (_) {},
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
        darkTheme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return (
      router: router,
      reader: reader,
      readAloud: readAloud,
      engine: engine,
    );
  }

  testWidgets('hides Read aloud button when platform engine is unsupported', (
    tester,
  ) async {
    await pumpReader(tester, supported: false);
    expect(find.byKey(const ValueKey('reader_read_aloud')), findsNothing);
  });

  testWidgets(
    'starts Read aloud, opens voice sheet, and stops cleanly on leaving reader',
    (tester) async {
      final harness = await pumpReader(tester, supported: true);

      expect(find.byKey(const ValueKey('reader_read_aloud')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('reader_read_aloud')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('book_read_aloud_bar')), findsOneWidget);
      expect(harness.readAloud.isPlaying, isTrue);
      expect(harness.engine.spoken, isNotEmpty);

      // Open the voice sheet from the Read Aloud bar.
      await tester.tap(find.byKey(const ValueKey('book_read_aloud_voice')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('book_read_aloud_voice_sheet')),
        findsOneWidget,
      );
      expect(find.text('Samantha (Enhanced)'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('book_read_aloud_voice_close')),
      );
      await tester.pumpAndSettle();

      // Navigating away from BookReaderPage stops Read Aloud cleanly.
      harness.router.go(AppRoutes.books);
      await tester.pumpAndSettle();
      expect(find.text('books page'), findsOneWidget);
      expect(harness.readAloud.active, isFalse);
      expect(harness.engine.stopCount, greaterThan(0));
    },
  );
}

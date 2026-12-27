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
import 'package:quark/services/read_aloud_engine.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_read_aloud.dart';
import '../support/pump.dart';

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
      FakeReadAloudEngine engine,
    })
  >
  pumpReader(
    WidgetTester tester, {
    required bool supported,
    List<ReadAloudVoice> voices = const [voice],
  }) async {
    const path = 'books/moby-dick.epub';
    final reachable = StreamController<void>.broadcast();
    addTearDown(reachable.close);
    final engine = FakeReadAloudEngine(supported: supported, voices: voices);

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
      createAudioSession: FakeReadAloudAudioSession.new,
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

    final router = await pumpRouted(
      tester,
      size: wideViewport,
      brightness: Brightness.light,
      darkTheme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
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
      // The handle sits on the sheet's own color, not a strip of another.
      final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
      expect(sheet.showDragHandle, isTrue);
      expect(
        sheet.backgroundColor,
        tester
            .widget<Material>(
              find.byKey(const ValueKey('book_read_aloud_voice_sheet')),
            )
            .color,
      );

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

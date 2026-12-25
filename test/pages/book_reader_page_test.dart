// cspell:ignore Moby Loomings OEBPS

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_search_page.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/book_selection_actions.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/book_reader/book_reader_body.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

List<QuarkDocumentBlock> _chapter(int index) => [
  QuarkDocumentHeading(
    level: 1,
    runs: [QuarkDocumentRun(text: 'Chapter ${index + 1}')],
    characters: 9,
  ),
  for (var i = 0; i < 3; i++)
    QuarkDocumentParagraph(
      runs: [QuarkDocumentRun(text: 'Words of chapter ${index + 1}, part $i.')],
      characters: 26,
    ),
];

/// The book reader page (#4842, #4849): each state it can be in, the bars
/// that hide for reading, the menu, closing back to where the book was
/// opened, the other-device resume notice with Go back, and background saving.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  const book = BookManifest(
    title: 'Treasure Island',
    chapterSizes: [100, 100, 100],
  );

  Future<({GoRouter router, BookReaderController controller})> pumpReader(
    WidgetTester tester, {
    Future<BookManifest> Function()? manifest,
    ReadingState state = const ReadingState(),
    LocalReadingPlace? localPlace,
    String deviceName = 'Pixel 8',
    String from = AppRoutes.books,
    Size size = const Size(1280, 800),
    bool settle = true,
    List<ReaderSettings?>? kept,
    List<Book> library = const [],
    ReaderSettings? stored,
    bool tipsSeen = true,
    void Function(bool seen)? onSaveTipsSeen,
    DateTime Function() clock = DateTime.now,
    List<bool>? wakelockEvents,
    List<List<DeviceOrientation>>? orientationCalls,
    List<QuarkDocumentBlock> Function(int index) chapter = _chapter,
    SearchBookFn? searchBook,
    void Function(Uri uri)? openExternal,
    List<({String locator, double progress, String? deviceName})>? saved,
    QuarkDocumentImageBuilder? imageBuilder,
    List<ReadingAnnotation> initialAnnotations = const [],
    Future<List<ReadingAnnotation>> Function(String relPath, {String? serial})?
    listAnnotations,
    Future<ReadingAnnotation> Function(ReadingAnnotation)? saveAnnotation,
    Future<void> Function(String id)? deleteAnnotation,
    ListBookExportFilesFn? listFiles,
    UploadBookNotesFn? uploadBytes,
    List<({Book book, bool finished})>? finishedCalls,
    Object? finishError,
    BookReadingMode? readingMode,
    bool openNotebook = false,
  }) async {
    setViewport(tester, size);
    const path = 'books/treasure-island.epub';
    var cached = localPlace;
    var nextId = 0;
    final reachable = StreamController<void>.broadcast();
    addTearDown(reachable.close);
    final controller = BookReaderController(
      path: path,
      onReachable: reachable.stream,
      loadDeviceName: () async => deviceName,
      loadDeviceId: () async => 'device-pixel-8',
      loadLocalPlace: (relPath, {serial}) async => cached,
      saveLocalPlace: (relPath, place, {serial}) async => cached = place,
      deleteLocalPlace: (relPath, {serial}) async => cached = null,
      loadManifest: (path, {serial}) => manifest?.call() ?? Future.value(book),
      loadChapter: (path, index, {serial}) async => chapter(index),
      searchBook:
          searchBook ??
          (_, _, {serial, cursor}) async => const BookSearchPage(hits: []),
      loadReadingState: (relPath, {serial}) async => state,
      saveReadingState:
          (
            relPath, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async {
            saved?.add((
              locator: locator,
              progress: progress,
              deviceName: deviceName,
            ));
            return ReadingState(
              locator: locator,
              progress: progress,
              deviceName: deviceName ?? '',
            );
          },
      loadReaderSettings: () => readingMode == null
          ? stored
          : (stored ?? const ReaderSettings()).copyWith(
              readingMode: readingMode,
            ),
      clock: clock,
      keepScreenOn: (on) => wakelockEvents?.add(on),
      saveReaderSettings: (settings) async => kept?.add(settings),
      loadReaderTipsSeen: () => tipsSeen,
      saveReaderTipsSeen: (seen) async => onSaveTipsSeen?.call(seen),
      listBooks: (sort, filters) async => library,
      loadFont: (font, {regularOnly = false}) async {},
      listAnnotations:
          listAnnotations ?? (relPath, {serial}) async => initialAnnotations,
      saveAnnotation: saveAnnotation ?? (annotation) async => annotation,
      deleteAnnotation: deleteAnnotation ?? (id) async {},
      listFiles: listFiles ?? (_) async => const <FileNode>[],
      uploadBytes:
          uploadBytes ??
          (
            folder,
            name,
            bytes, {
            serial,
            overwrite = false,
            keepBoth = false,
          }) async => [name],
      generateId: () => '00000000-0000-4000-8000-00000000000${++nextId}',
      annotationRetryDelay: Duration.zero,
      setFinished: (book, {required finished}) async {
        if (finishError != null) throw finishError;
        finishedCalls?.add((book: book, finished: finished));
      },
      setOrientations: (orientations) async =>
          orientationCalls?.add(orientations),
    );
    addTearDown(controller.dispose);
    final router = GoRouter(
      initialLocation: AppRoutes.bookReaderPath(path, from: from),
      routes: [
        GoRoute(
          path: AppRoutes.books,
          builder: (_, _) => const Scaffold(body: Text('books page')),
        ),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (_, state) => Scaffold(body: Text('viewing ${state.uri}')),
        ),
        GoRoute(
          path: '${AppRoutes.bookReader}/:path(.*)',
          builder: (_, state) => BookReaderPage(
            filePath: state.pathParameters['path'] ?? '',
            controller: controller,
            openExternal: openExternal ?? (_) {},
            imageBuilder: imageBuilder,
            openNotebook: openNotebook,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        routerConfig: router,
      ),
    );
    // A chapter still loading off screen shows a loader that never settles.
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    return (router: router, controller: controller);
  }

  final menu = find.byKey(const ValueKey('book_reader_menu'));

  // #4893: after the last page, the next book in the series, one tap away.
  testWidgets('offers the next book in the series at the end', (tester) async {
    const next = Book(
      path: 'books/treasure-island-2.epub',
      fileName: 'treasure-island-2.epub',
      title: 'Back to Treasure Island',
      series: 'Treasure',
      seriesIndex: 2,
    );
    final (:router, controller: _) = await pumpReader(
      tester,
      state: ReadingState(
        locator: ReadingState.encodeBookLocator(const BookLocator(chapter: 2)),
      ),
      settle: false,
      library: const [
        Book(
          path: 'books/treasure-island.epub',
          fileName: 'treasure-island.epub',
          series: 'Treasure',
          seriesIndex: 1,
        ),
        next,
      ],
    );
    final button = find.byKey(
      const ValueKey('book_next_books/treasure-island-2.epub'),
    );
    await tester.scrollUntilVisible(
      button,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Next: Back to Treasure Island'), findsOneWidget);
    // Fully inside the book's view, clear of the scrubber under it (#4846).
    await tester.ensureVisible(button);
    await tester.pump();

    await tester.tap(button);
    await tester.pump();
    await tester.pump();
    expect(
      router.routerDelegate.currentConfiguration.uri.toString(),
      AppRoutes.viewFilePath(next.path, from: AppRoutes.books),
    );
  });

  for (final (label, size) in [
    ('a phone', const Size(360, 640)),
    ('a desktop', const Size(1280, 800)),
  ]) {
    testWidgets('shows the book under its title on $label', (tester) async {
      await pumpReader(tester, size: size);

      expect(find.text('Treasure Island'), findsOneWidget);
      expect(find.byType(QuarkBookView), findsOneWidget);
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(menu, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('opens where the reader left off', (tester) async {
    await pumpReader(
      tester,
      state: ReadingState(
        locator: ReadingState.encodeBookLocator(const BookLocator(chapter: 2)),
      ),
      settle: false,
    );
    // Chapter 3 starts the page, below its chapter break; chapter 2 is
    // above the screen.
    final top = tester.getTopLeft(find.byType(QuarkBookView)).dy;
    expect(tester.getTopLeft(find.text('Chapter 3')).dy, closeTo(top, 96));
    final before = find.text('Chapter 2');
    if (before.evaluate().isNotEmpty) {
      expect(tester.getBottomLeft(before).dy, lessThanOrEqualTo(top));
    }
  });

  testWidgets('shows a loader while the book opens', (tester) async {
    final opening = Completer<BookManifest>();
    await pumpReader(tester, manifest: () => opening.future, settle: false);
    expect(find.byType(QuarkLoader), findsOneWidget);

    opening.complete(book);
    await tester.pumpAndSettle();
    expect(find.byType(QuarkLoader), findsNothing);
    expect(find.text('Chapter 1'), findsOneWidget);
  });

  testWidgets('a failure says so, and Retry opens the book', (tester) async {
    var fail = true;
    await pumpReader(
      tester,
      manifest: () async {
        if (fail) throw const ApiException(500);
        return book;
      },
    );
    expect(
      find.text(Errors.message(const ApiException(500), 'open the book')),
      findsOneWidget,
    );

    fail = false;
    await tester.tap(find.byKey(const ValueKey('book_view_retry')));
    await tester.pumpAndSettle();
    expect(find.text('Chapter 1'), findsOneWidget);
  });

  testWidgets('a protected book says why, with Download only', (tester) async {
    await pumpReader(
      tester,
      manifest: () async => const BookManifest(
        title: 'Locked',
        chapterSizes: [1],
        unreadable: BookRefusalCode.protected,
      ),
    );
    expect(
      find.text(
        "This book is locked by the store it came from, so Quark can't "
        'open it.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('book_refusal_download')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_refusal_open_with')), findsNothing);
    expect(find.byType(QuarkBookView), findsNothing);
  });

  testWidgets('a fixed-layout book says why, with Download and Open with', (
    tester,
  ) async {
    await pumpReader(
      tester,
      manifest: () async => const BookManifest(
        title: 'Picture book',
        chapterSizes: [1],
        unreadable: BookRefusalCode.fixedLayout,
      ),
    );
    expect(
      find.text("This book has a fixed page design that Quark can't show yet."),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('book_refusal_download')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_refusal_open_with')),
      findsOneWidget,
    );
  });

  testWidgets('tapping the middle of the page hides and shows the bar', (
    tester,
  ) async {
    await pumpReader(tester);
    final view = find.byType(QuarkBookView);
    final prev = find.byKey(const ValueKey('book_page_previous'));
    final next = find.byKey(const ValueKey('book_page_next'));
    expect(prev, findsOneWidget);
    expect(next, findsOneWidget);

    await tester.tapAt(tester.getCenter(view));
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    expect(find.text('Treasure Island'), findsNothing);
    expect(prev, findsNothing);
    expect(next, findsNothing);

    await tester.tapAt(tester.getCenter(view));
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
    expect(prev, findsOneWidget);
    expect(next, findsOneWidget);

    // The sides are kept for turning pages.
    final rect = tester.getRect(view);
    await tester.tapAt(Offset(rect.left + 20, rect.center.dy));
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
  });

  testWidgets('the bar stays for a screen reader', (tester) async {
    await pumpReader(tester);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();

    await tester.tapAt(tester.getCenter(find.byType(QuarkBookView)));
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
  });

  testWidgets('the menu offers Download and Open with', (tester) async {
    await pumpReader(tester);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('book_reader_download')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_reader_open_with')), findsOneWidget);
  });

  testWidgets('back returns to Books', (tester) async {
    final result = await pumpReader(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(
      result.router.routeInformationProvider.value.uri.path,
      AppRoutes.books,
    );
    expect(find.text('books page'), findsOneWidget);
  });

  group('Resume sync and other-device notice (#4849)', () {
    final notice = find.byKey(const ValueKey('book_resume_notice'));
    final goBack = find.byKey(const ValueKey('book_resume_go_back'));
    final dismiss = find.byKey(const ValueKey('book_resume_dismiss'));

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets(
        'shows quiet non-blocking notice on $label and Go back jumps to '
        'this device\'s last place',
        (tester) async {
          final saved =
              <({String locator, double progress, String? deviceName})>[];
          await pumpReader(
            tester,
            size: size,
            settle: false,
            saved: saved,
            localPlace: LocalReadingPlace(
              locator: ReadingState.encodeBookLocator(
                const BookLocator(chapter: 0),
              ),
              progress: 0.0,
              updatedAt: DateTime.utc(2026, 12, 16, 9, 0),
              deviceId: 'device-pixel-8',
              deviceName: 'Pixel 8',
            ),
            state: ReadingState(
              locator: ReadingState.encodeBookLocator(
                const BookLocator(chapter: 2),
              ),
              progress: 0.66,
              deviceName: "Dana's iPad",
              updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
            ),
          );

          // Opened at Dana's iPad's place (Chapter 3) with a non-blocking notice.
          expect(find.byType(AlertDialog), findsNothing);
          expect(notice, findsOneWidget);
          expect(
            find.text("Picked up where you left off on Dana's iPad"),
            findsOneWidget,
          );
          expect(goBack, findsOneWidget);
          expect(tester.takeException(), isNull);

          final viewTop = tester.getTopLeft(find.byType(QuarkBookView)).dy;
          expect(
            tester.getTopLeft(find.text('Chapter 3')).dy,
            closeTo(viewTop, 96),
          );

          // Tapping Go back clears the notice and jumps back to Chapter 1.
          await tester.tap(goBack);
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }

          expect(notice, findsNothing);
          expect(
            tester.getTopLeft(find.text('Chapter 1')).dy,
            closeTo(viewTop, 96),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'unnamed other device uses fallback copy and Dismiss keeps current place',
      (tester) async {
        await pumpReader(
          tester,
          settle: false,
          localPlace: LocalReadingPlace(
            locator: ReadingState.encodeBookLocator(
              const BookLocator(chapter: 0),
            ),
            progress: 0.0,
            updatedAt: DateTime.utc(2026, 12, 16, 9, 0),
            deviceId: 'device-pixel-8',
            deviceName: 'Pixel 8',
          ),
          state: ReadingState(
            locator: ReadingState.encodeBookLocator(
              const BookLocator(chapter: 2),
            ),
            progress: 0.66,
            deviceName: '',
            updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
          ),
        );

        expect(
          find.text('Picked up where you left off on another device'),
          findsOneWidget,
        );

        await tester.tap(dismiss);
        await tester.pump();

        expect(notice, findsNothing);
        final viewTop = tester.getTopLeft(find.byType(QuarkBookView)).dy;
        expect(
          tester.getTopLeft(find.text('Chapter 3')).dy,
          closeTo(viewTop, 96),
        );
      },
    );

    testWidgets('moving the app to the background flushes a pending reading '
        'place immediately', (tester) async {
      final saved = <({String locator, double progress, String? deviceName})>[];
      final result = await pumpReader(tester, saved: saved);

      result.controller.savePosition(const BookLocator(chapter: 1, block: 2));
      expect(saved, isEmpty);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      expect(saved, hasLength(1));
      expect(
        ReadingState(locator: saved.single.locator).bookLocator,
        const BookLocator(chapter: 1, block: 2),
      );
      expect(saved.single.deviceName, 'Pixel 8');
    });
  });

  group('Text and page (#4853)', () {
    final aa = find.byKey(const ValueKey('reader_settings'));
    final panel = find.byKey(const ValueKey('reader_settings_panel'));
    final up = find.byKey(const ValueKey('reader_size_up'));
    final view = find.byType(QuarkBookView);

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets('Aa opens the panel beside the page on $label', (
        tester,
      ) async {
        await pumpReader(tester, size: size);
        expect(panel, findsNothing);

        await tester.tap(aa);
        await tester.pumpAndSettle();

        expect(panel, findsOneWidget);
        final pageRect = tester.getRect(view);
        expect(pageRect.overlaps(tester.getRect(panel)), isFalse);
        expect(pageRect.height, greaterThan(size.height / 3));
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('reader_settings_close')));
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
      });
    }

    testWidgets('a larger size keeps the top paragraph on screen', (
      tester,
    ) async {
      final kept = <ReaderSettings?>[];
      await pumpReader(
        tester,
        size: const Size(360, 640),
        state: ReadingState(
          locator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 1, block: 2),
          ),
        ),
        settle: false,
        kept: kept,
      );
      const top = 'Words of chapter 2, part 1.';
      final initialPageRect = tester.getRect(view);
      final initialRect = tester.getRect(find.text(top));
      expect(initialRect.top, greaterThanOrEqualTo(initialPageRect.top));
      expect(initialRect.bottom, lessThanOrEqualTo(initialPageRect.bottom));

      await tester.tap(aa);
      await tester.pump();
      await tester.ensureVisible(up);
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.tap(up);
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 100));

      expect(kept, hasLength(6));
      expect(kept.last!.textSize, greaterThan(30));
      expect(
        tester.widget<QuarkBookView>(view).style.fontSize,
        kept.last!.textSize,
      );
      final block = find.byKey(const ValueKey('book_block_1_2'));
      expect(block, findsOneWidget);
      final rect = tester.getRect(block);
      final pageRect = tester.getRect(view);
      expect(rect.top, greaterThanOrEqualTo(pageRect.top));
      expect(rect.top, lessThan(pageRect.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Reset asks first, then goes back to the start', (
      tester,
    ) async {
      final kept = <ReaderSettings?>[];
      await pumpReader(tester, kept: kept);
      await tester.tap(aa);
      await tester.pumpAndSettle();
      await tester.tap(up);
      await tester.pumpAndSettle();

      final reset = find.byKey(const ValueKey('reader_reset'));
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader_reset_cancel')));
      await tester.pumpAndSettle();
      expect(kept, hasLength(1), reason: 'Cancel keeps the size');

      await tester.tap(reset);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader_reset_confirm')));
      await tester.pumpAndSettle();
      expect(kept.last, isNull);
      expect(find.text('Size 4 of 13'), findsOneWidget);
    });

    testWidgets('a font is drawn in its own face and changes the book', (
      tester,
    ) async {
      final kept = <ReaderSettings?>[];
      await pumpReader(tester, kept: kept);
      expect(
        tester.widget<QuarkBookView>(view).style.fontFamily,
        BookFont.newsreader.fontFamily,
      );
      await tester.tap(aa);
      await tester.pumpAndSettle();

      final literata = find.byKey(const ValueKey('reader_font_literata'));
      await tester.ensureVisible(literata);
      await tester.pumpAndSettle();
      expect(
        tester.widget(find.byKey(const ValueKey('reader_font_newsreader'))),
        isA<FilledButton>(),
      );
      await tester.tap(literata);
      await tester.pumpAndSettle();

      expect(kept.last!.font, BookFont.literata);
      expect(tester.widget(literata), isA<FilledButton>());
      expect(
        tester.widget<QuarkBookView>(view).style.fontFamily,
        BookFont.literata.fontFamily,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'every layout control updates the page and keeps the top paragraph (#4856)',
      (tester) async {
        final kept = <ReaderSettings?>[];
        await pumpReader(
          tester,
          size: const Size(360, 640),
          state: ReadingState(
            locator: ReadingState.encodeBookLocator(
              const BookLocator(chapter: 1, block: 2),
            ),
          ),
          settle: false,
          kept: kept,
        );
        final block = find.byKey(const ValueKey('book_block_1_2'));
        const top = 'Words of chapter 2, part 1.';
        expect(find.textContaining(top), findsOneWidget);
        await tester.tap(aa);
        await tester.pump();

        Future<void> tapLayout(String key) async {
          final button = find.byKey(ValueKey(key));
          await tester.ensureVisible(button);
          await tester.pump();
          await tester.tap(button);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(
            find.textContaining(top),
            findsOneWidget,
            reason: 'after $key',
          );
          expect(block, findsOneWidget, reason: 'after $key');
          final pageRect = tester.getRect(view);
          expect(
            tester.getRect(block).top,
            closeTo(pageRect.top, 32),
            reason: 'place kept after $key',
          );
        }

        await tapLayout('reader_line_spacing_4');
        await tapLayout('reader_margin_4');
        await tapLayout('reader_paragraph_indent');
        await tapLayout('reader_align_justify');
        await tapLayout('reader_letter_spacing_3');
        await tapLayout('reader_word_spacing_3');

        final style = tester.widget<QuarkBookView>(view).style;
        expect(style.lineHeight, 2.0);
        expect(style.sideMargin, 48);
        expect(style.paragraphSpacing, 0);
        expect(style.paragraphIndent, greaterThan(0));
        expect(style.textAlign, BookTextAlign.justify);
        expect(style.letterSpacing, greaterThan(0));
        expect(style.wordSpacing, greaterThan(0));
        expect(kept, hasLength(6));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Page color (#4859)', () {
    final aa = find.byKey(const ValueKey('reader_settings'));
    final view = find.byType(QuarkBookView);
    final palettes = QuarkReaderPalettes.standard;
    final dark = QuarkThemeColor.classic.tokensFor(Brightness.dark);
    final light = QuarkThemeColor.classic.tokensFor(Brightness.light);

    // The page's colors, and the bar's, are the theme's tokens where each is
    // drawn.
    Color pageOf(WidgetTester tester) =>
        QuarkTokens.of(tester.element(view)).background;
    Color barOf(WidgetTester tester) =>
        QuarkTokens.of(tester.element(find.text('Treasure Island'))).chrome;

    Future<void> tapInPanel(WidgetTester tester, String key) async {
      final target = find.byKey(ValueKey(key));
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    testWidgets('each swatch colors the page and the bar', (tester) async {
      final kept = <ReaderSettings?>[];
      await pumpReader(tester, kept: kept);
      expect(pageOf(tester), dark.background);
      await tester.tap(aa);
      await tester.pumpAndSettle();

      for (final palette in palettes.all) {
        await tapInPanel(tester, 'reader_color_${palette.id}');
        expect(pageOf(tester), palette.page, reason: palette.id);
        expect(barOf(tester), palette.page, reason: palette.id);
        expect(kept.last?.pageColor, palette.id);
        expect(
          tester
              .widget<BookReaderBody>(find.byType(BookReaderBody))
              .dimPictures,
          palette.isDark,
          reason: palette.id,
        );
      }
      // Black was the last dark one picked, so the night uses it.
      expect(kept.last?.nightColor, 'black');

      await tapInPanel(tester, 'reader_color_match');
      expect(pageOf(tester), dark.background);
      expect(kept.last?.pageColor, isNull);
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Match the app follows a change of the app theme', (
      tester,
    ) async {
      final (:router, controller: _) = await pumpReader(tester);
      expect(pageOf(tester), dark.background);

      await tester.pumpWidget(
        MaterialApp.router(
          theme: QuarkTheme.from(light, Brightness.light),
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();
      expect(pageOf(tester), light.background);
      expect(barOf(tester), light.chrome);
    });

    testWidgets('a chosen color stays when the app theme changes', (
      tester,
    ) async {
      final (:router, controller: _) = await pumpReader(
        tester,
        stored: const ReaderSettings(pageColor: 'sepia'),
      );
      expect(pageOf(tester), palettes.sepia.page);

      await tester.pumpWidget(
        MaterialApp.router(
          theme: QuarkTheme.from(light, Brightness.light),
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();
      expect(pageOf(tester), palettes.sepia.page);
    });

    testWidgets('Dark at night switches at its times', (tester) async {
      var now = DateTime(2026, 12, 17, 20, 59, 30);
      await pumpReader(
        tester,
        clock: () => now,
        stored: const ReaderSettings(
          pageColor: 'white',
          darkAtNight: true,
          nightColor: 'black',
        ),
      );
      expect(pageOf(tester), palettes.white.page);

      now = DateTime(2026, 12, 17, 21);
      await tester.pump(const Duration(seconds: 30));
      expect(pageOf(tester), palettes.black.page);

      now = DateTime(2026, 12, 18, 7);
      await tester.pump(const Duration(hours: 10));
      expect(pageOf(tester), palettes.white.page);
    });

    testWidgets('a hard-to-read pair of your own colors gets a note', (
      tester,
    ) async {
      await pumpReader(
        tester,
        stored: const ReaderSettings(
          pageColor: QuarkReaderPalette.customId,
          customPage: Color(0xFFFFF9C4),
          customText: Color(0xFFFFE082),
        ),
      );
      expect(pageOf(tester), const Color(0xFFFFF9C4));
      await tester.tap(aa);
      await tester.pumpAndSettle();
      final note = find.byKey(const ValueKey('reader_contrast_note'));
      await tester.ensureVisible(note);
      expect(note, findsOneWidget);

      // A readable text color takes the note away.
      await tapInPanel(tester, 'reader_custom_text_0');
      expect(note, findsNothing);
    });
  });
  group('moving around (#4846)', () {
    const withContents = BookManifest(
      title: 'Treasure Island',
      chapterSizes: [100, 100, 100],
      contents: [
        BookContentsEntry(title: 'The Old Sea-dog', chapter: 0),
        BookContentsEntry(title: 'Black Dog', chapter: 1),
        BookContentsEntry(title: 'The Black Spot', chapter: 2),
      ],
    );
    final contentsButton = find.byKey(const ValueKey('reader_contents'));
    final contentsPanel = find.byKey(const ValueKey('book_contents_panel'));
    final back = find.byKey(const ValueKey('book_back'));
    final view = find.byType(QuarkBookView);

    double topOf(WidgetTester tester, String text) =>
        tester.getTopLeft(find.text(text)).dy - tester.getTopLeft(view).dy;

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets('contents jumps to a chapter, and the chip comes back, on '
          '$label', (tester) async {
        await pumpReader(
          tester,
          size: size,
          manifest: () async => withContents,
          settle: false,
        );
        await tester.tap(contentsButton);
        await tester.pump();
        expect(contentsPanel, findsOneWidget);
        expect(
          find.bySemanticsLabel('The Old Sea-dog, where you are now'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('book_contents_entry_2')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(contentsPanel, findsNothing);
        expect(topOf(tester, 'Chapter 3'), closeTo(0, 96));
        expect(find.text('Back to The Old Sea-dog'), findsOneWidget);

        await tester.tap(back);
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(topOf(tester, 'Chapter 1'), closeTo(0, 96));
        expect(back, findsNothing);
      });
    }

    testWidgets('the system back returns from a jump before it closes the '
        'book', (tester) async {
      final (:router, controller: _) = await pumpReader(
        tester,
        manifest: () async => withContents,
        settle: false,
      );
      await tester.tap(find.byKey(const ValueKey('book_scrubber_next')));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(back, findsOneWidget);

      await tester.binding.handlePopRoute();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(BookReaderPage), findsOneWidget);
      expect(back, findsNothing);
      expect(topOf(tester, 'Chapter 1'), closeTo(0, 96));

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, AppRoutes.books);
    });

    testWidgets('dismissing the chip keeps the reader where they are', (
      tester,
    ) async {
      await pumpReader(
        tester,
        manifest: () async => withContents,
        settle: false,
      );
      await tester.tap(find.byKey(const ValueKey('book_scrubber_next')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('book_back_dismiss')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(back, findsNothing);
      expect(topOf(tester, 'Chapter 2'), closeTo(0, 96));
    });

    testWidgets('the scrubber goes with the bars', (tester) async {
      await pumpReader(tester, manifest: () async => withContents);
      final scrubber = find.byType(QuarkBookScrubber);
      expect(scrubber, findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('book_scrubber_label')))
            .data,
        'The Old Sea-dog · 0%',
      );

      await tester.tapAt(tester.getCenter(view));
      await tester.pumpAndSettle();
      expect(scrubber, findsNothing);
    });

    testWidgets('a link in the book jumps there; a web link asks first', (
      tester,
    ) async {
      final opened = <Uri>[];
      await pumpReader(
        tester,
        manifest: () async => withContents,
        openExternal: opened.add,
        settle: false,
        chapter: (index) => [
          ..._chapter(index),
          if (index == 0)
            const QuarkDocumentParagraph(
              runs: [
                QuarkDocumentRun(
                  text: 'See the map.',
                  locator: QuarkDocumentLocator(spine: 2),
                  linkIndex: 0,
                ),
                QuarkDocumentRun(
                  text: ' Visit the museum.',
                  link: 'https://example.com/museum',
                  linkIndex: 1,
                ),
              ],
              characters: 29,
            ),
        ],
      );
      final inBook = find.byKey(const ValueKey('book_link_0_0'));
      final web = find.byKey(const ValueKey('book_link_0_1'));

      await tester.tap(web);
      await tester.pump();
      expect(find.text('Open this link?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('book_link_open_cancel')));
      await tester.pump();
      expect(opened, isEmpty);

      await tester.tap(web);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('book_link_open_confirm')));
      await tester.pump();
      expect(opened, [Uri.parse('https://example.com/museum')]);

      await tester.tap(inBook);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(topOf(tester, 'Chapter 3'), closeTo(0, 96));
      expect(back, findsOneWidget);
    });
  });

  group('footnotes and picture zoom (#4877)', () {
    const withNotes = BookManifest(
      title: 'Moby-Dick',
      chapterSizes: [100, 100],
      contents: [
        BookContentsEntry(title: 'Loomings', chapter: 0),
        BookContentsEntry(title: 'Notes', chapter: 1),
      ],
    );

    List<QuarkDocumentBlock> chaptersWithNotesAndPicture(int index) =>
        switch (index) {
          0 => const [
            QuarkDocumentHeading(
              level: 1,
              runs: [QuarkDocumentRun(text: 'Loomings')],
              characters: 8,
            ),
            QuarkDocumentParagraph(
              runs: [
                QuarkDocumentRun(text: 'The whale is a fish.'),
                QuarkDocumentRun(
                  text: '1',
                  locator: QuarkDocumentLocator(spine: 1, anchor: 'fn1'),
                  noteRef: true,
                  linkIndex: 0,
                ),
                QuarkDocumentRun(text: ' Missing.'),
                QuarkDocumentRun(
                  text: '2',
                  locator: QuarkDocumentLocator(spine: 1, anchor: 'missing_fn'),
                  noteRef: true,
                  linkIndex: 1,
                ),
              ],
              characters: 32,
            ),
            QuarkDocumentImage(
              part: 'OEBPS/whale.png',
              alt: 'An engraved sperm whale breaching at sea.',
              width: 300,
              height: 200,
            ),
            QuarkDocumentParagraph(
              runs: [QuarkDocumentRun(text: 'After the picture.')],
              characters: 18,
            ),
          ],
          _ => [
            const QuarkDocumentHeading(
              level: 1,
              runs: [QuarkDocumentRun(text: 'Notes')],
              characters: 5,
            ),
            for (var i = 0; i < 12; i++)
              QuarkDocumentParagraph(
                note: 'fn1',
                anchors: i == 0 ? const ['fn1'] : const [],
                runs: [
                  QuarkDocumentRun(
                    text: i == 0
                        ? 'By the old statutory law of England.'
                        : 'More detail on paragraph $i of the note.',
                  ),
                ],
                characters: 40,
              ),
            const QuarkDocumentParagraph(
              anchors: ['missing_fn'],
              runs: [QuarkDocumentRun(text: 'Plain anchor without note tag.')],
              characters: 30,
            ),
          ],
        };

    final noteSheet = find.byKey(const ValueKey('book_note_sheet'));
    final view = find.byType(QuarkBookView);

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets('footnote pops up in reader font and colors without moving '
          'the page, and Go to note jumps with Back chip on $label', (
        tester,
      ) async {
        final sepia = QuarkReaderPalettes.standard.sepia;
        await pumpReader(
          tester,
          size: size,
          manifest: () async => withNotes,
          stored: const ReaderSettings(
            pageColor: 'sepia',
            textSize: 24,
            font: BookFont.literata,
          ),
          chapter: chaptersWithNotesAndPicture,
          imageBuilder: (_, image) => ColoredBox(
            key: ValueKey('img_${image.part}'),
            color: Colors.blueGrey,
          ),
          settle: false,
        );

        final headingBefore = tester.getTopLeft(find.text('Loomings')).dy;
        await tester.tap(find.byKey(const ValueKey('book_link_0_0')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(noteSheet, findsOneWidget);
        expect(
          find.text('By the old statutory law of England.'),
          findsOneWidget,
        );
        expect(
          tester.getTopLeft(find.text('Loomings')).dy,
          headingBefore,
          reason: 'page underneath must not move',
        );

        // Styled in the reader's sepia palette and font size.
        final sheetTokens = QuarkTokens.of(tester.element(noteSheet));
        expect(sheetTokens.foreground, sepia.text);
        final noteText = tester.widget<Text>(
          find
              .descendant(
                of: find.byKey(const ValueKey('book_note_block_0')),
                matching: find.byType(Text),
              )
              .first,
        );
        expect(
          noteText.textSpan?.style?.fontFamily,
          BookFont.literata.fontFamily,
        );
        expect(noteText.textSpan?.style?.fontSize, 24);
        expect(noteText.textSpan?.style?.color, sepia.text);

        // Never covers the whole page on a phone.
        final sheetRect = tester.getRect(noteSheet);
        final viewRect = tester.getRect(view);
        expect(sheetRect.height, lessThan(viewRect.height * 0.55));
        expect(tester.takeException(), isNull);

        // "Go to note" navigates via #4846's jump/back-chip mechanism.
        await tester.tap(find.byKey(const ValueKey('book_note_go_to')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(noteSheet, findsNothing);
        expect(find.text('Back to Loomings'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('book_back')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byKey(const ValueKey('book_back')), findsNothing);
        expect(find.text('Loomings'), findsOneWidget);
      });
    }

    testWidgets('system back closes an open footnote before leaving the book', (
      tester,
    ) async {
      await pumpReader(
        tester,
        size: const Size(360, 640),
        manifest: () async => withNotes,
        chapter: chaptersWithNotesAndPicture,
        imageBuilder: (_, image) => ColoredBox(
          key: ValueKey('img_${image.part}'),
          color: Colors.blueGrey,
        ),
        settle: false,
      );

      await tester.tap(find.byKey(const ValueKey('book_link_0_0')));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(noteSheet, findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(noteSheet, findsNothing);
      expect(find.byType(BookReaderPage), findsOneWidget);
    });

    testWidgets('a missing note reference falls back to a plain link', (
      tester,
    ) async {
      await pumpReader(
        tester,
        manifest: () async => withNotes,
        chapter: chaptersWithNotesAndPicture,
        imageBuilder: (_, image) => ColoredBox(
          key: ValueKey('img_${image.part}'),
          color: Colors.blueGrey,
        ),
        settle: false,
      );

      await tester.tap(find.byKey(const ValueKey('book_link_0_1')));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(noteSheet, findsNothing);
      expect(find.text('Plain anchor without note tag.'), findsOneWidget);
      expect(find.text('Back to Loomings'), findsOneWidget);
    });

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets('tapping a picture opens full-screen zoom view undimmed '
          'with alt caption, and Close returns to the same page on $label', (
        tester,
      ) async {
        await pumpReader(
          tester,
          size: size,
          manifest: () async => withNotes,
          stored: const ReaderSettings(pageColor: 'dark', dimPictures: true),
          chapter: chaptersWithNotesAndPicture,
          imageBuilder: (_, image) => ColoredBox(
            key: ValueKey('img_${image.part}'),
            color: Colors.blueGrey,
          ),
          settle: false,
        );

        final inlineImg = find.byKey(const ValueKey('img_OEBPS/whale.png'));
        // Inline picture is dimmed on a dark page with dimPictures enabled.
        final inlineOpacity = tester.widget<Opacity>(
          find.ancestor(of: inlineImg, matching: find.byType(Opacity)).first,
        );
        expect(inlineOpacity.opacity, lessThan(1.0));

        final headingBefore = tester.getTopLeft(find.text('Loomings')).dy;
        await tester.tap(find.byKey(const ValueKey('book_block_0_2')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('book_picture_viewer')),
          findsOneWidget,
        );
        expect(
          find.text('An engraved sperm whale breaching at sea.'),
          findsOneWidget,
        );

        // Inside the zoom view, the picture is undimmed (no dimming Opacity).
        final zoomedImg = find.descendant(
          of: find.byKey(const ValueKey('book_picture_interactive')),
          matching: find.byKey(const ValueKey('img_OEBPS/whale.png')),
        );
        expect(zoomedImg, findsOneWidget);
        final zoomOpacities = tester.widgetList<Opacity>(
          find.ancestor(of: zoomedImg, matching: find.byType(Opacity)),
        );
        expect(zoomOpacities.every((o) => o.opacity == 1.0), isTrue);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('book_picture_close')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('book_picture_viewer')), findsNothing);
        expect(tester.getTopLeft(find.text('Loomings')).dy, headingBefore);
        // Tapping the picture did not toggle the top bar away.
        expect(menu, findsOneWidget);
      });
    }
  });

  group('Text selection (#4866)', () {
    Offset wordCenter(WidgetTester tester, String word) {
      final blockFinder = find.byKey(const ValueKey('book_block_0_1'));
      final paragraph = tester
          .renderObjectList<RenderParagraph>(
            find.descendant(of: blockFinder, matching: find.byType(RichText)),
          )
          .first;
      final plain = paragraph.text.toPlainText();
      final index = plain.indexOf(word);
      expect(index, greaterThanOrEqualTo(0));
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: index, extentOffset: index + word.length),
      );
      final box = boxes.first;
      return paragraph.localToGlobal(
        Offset((box.left + box.right) / 2, (box.top + box.bottom) / 2),
      );
    }

    testWidgets(
      'Copy writes selected text to the clipboard with confirmation and shows no placeholder actions',
      (tester) async {
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        await pumpReader(tester);

        await tester.longPressAt(wordCenter(tester, 'chapter'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('book_selection_menu')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_selection_action_copy')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_selection_action_search_in_book')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_selection_action_search_web')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_selection_action_highlight')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_selection_action_note')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_selection_action_look_up')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('book_selection_action_copy')),
        );
        await tester.pumpAndSettle();

        expect(copied, 'chapter');
        expect(find.text('Copied to clipboard'), findsOneWidget);
        expect(find.byKey(const ValueKey('book_selection_menu')), findsNothing);
      },
    );

    testWidgets(
      'Share is offered on iOS and Android only and invokes share sheet',
      (tester) async {
        final shared = <ShareParams>[];
        final previousShare = shareBookText;
        shareBookText = (params) async {
          shared.add(params);
          return const ShareResult('', ShareResultStatus.success);
        };
        addTearDown(() => shareBookText = previousShare);

        // Mobile platforms offer Share and hand the selected text to share_plus.
        for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          await pumpReader(tester, size: const Size(360, 640));
          await tester.longPressAt(wordCenter(tester, 'chapter'));
          await tester.pumpAndSettle();

          final shareButton = find.byKey(
            const ValueKey('book_selection_action_share'),
          );
          expect(
            shareButton,
            findsOneWidget,
            reason: 'Share must be offered on $platform',
          );
          await tester.tap(shareButton);
          await tester.pumpAndSettle();
        }
        expect(shared.map((p) => p.text).toList(), ['chapter', 'chapter']);

        // Desktop platforms omit Share.
        for (final platform in [
          TargetPlatform.macOS,
          TargetPlatform.linux,
          TargetPlatform.windows,
        ]) {
          debugDefaultTargetPlatformOverride = platform;
          await pumpReader(tester, size: const Size(1280, 800));
          await tester.longPressAt(wordCenter(tester, 'chapter'));
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey('book_selection_action_share')),
            findsNothing,
            reason: 'Share must not be offered on $platform',
          );
        }
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets('Search the web opens the browser only when tapped', (
      tester,
    ) async {
      final opened = <Uri>[];
      final previousOpen = openBookWebSearch;
      openBookWebSearch = (uri) async {
        opened.add(uri);
        return true;
      };
      addTearDown(() => openBookWebSearch = previousOpen);

      await pumpReader(tester);

      await tester.longPressAt(wordCenter(tester, 'chapter'));
      await tester.pumpAndSettle();

      // Selecting text alone must never open the browser.
      expect(opened, isEmpty);

      await tester.tap(
        find.byKey(const ValueKey('book_selection_action_search_web')),
      );
      await tester.pumpAndSettle();

      expect(opened, [bookWebSearchUri('chapter')]);
      expect(opened.single.queryParameters['q'], 'chapter');
      expect(find.byKey(const ValueKey('book_selection_menu')), findsNothing);
    });

    testWidgets(
      'tapping the middle of the page while text is selected clears selection instead of hiding bars',
      (tester) async {
        await pumpReader(tester);
        expect(find.byType(AppBar), findsOneWidget);

        await tester.longPressAt(wordCenter(tester, 'chapter'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('book_selection_menu')),
          findsOneWidget,
        );

        // Tap middle third below the text: clears selection, keeps top bar.
        final viewRect = tester.getRect(find.byType(QuarkBookView));
        await tester.tapAt(Offset(viewRect.center.dx, viewRect.bottom - 60));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('book_selection_menu')), findsNothing);
        expect(find.byType(AppBar), findsOneWidget);
      },
    );

    testWidgets(
      'Search in book from selection menu opens search pre-populated with selected text',
      (tester) async {
        final queries = <String>[];
        await pumpReader(
          tester,
          searchBook: (_, query, {serial, cursor}) async {
            queries.add(query);
            return const BookSearchPage(
              hits: [
                BookSearchHit(
                  locator: BookLocator(chapter: 1, block: 1, offset: 9),
                  length: 7,
                  chapter: 'Chapter 2',
                  snippet: 'Words of chapter 2, part 0.',
                  matchStart: 9,
                  matchEnd: 16,
                ),
              ],
            );
          },
        );

        await tester.longPressAt(wordCenter(tester, 'chapter'));
        await tester.pumpAndSettle();

        final searchAction = find.byKey(
          const ValueKey('book_selection_action_search_in_book'),
        );
        expect(searchAction, findsOneWidget);
        await tester.tap(searchAction);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('book_selection_menu')), findsNothing);
        expect(find.byKey(const ValueKey('book_search_panel')), findsOneWidget);
        expect(queries, ['chapter']);
        expect(
          find.byKey(const ValueKey('book_search_result_0')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('in-book search (#4876)', () {
    for (final (label, size) in [
      ('phone', const Size(360, 640)),
      ('wide', const Size(1280, 800)),
    ]) {
      testWidgets(
        'searches, taps a result with highlight and back chip, and steps matches ($label)',
        (tester) async {
          await pumpReader(
            tester,
            size: size,
            searchBook: (_, query, {serial, cursor}) async =>
                const BookSearchPage(
                  hits: [
                    BookSearchHit(
                      locator: BookLocator(chapter: 1, block: 1, offset: 0),
                      length: 5,
                      chapter: 'Chapter 2',
                      snippet: 'Words of chapter 2, part 0.',
                      matchStart: 0,
                      matchEnd: 5,
                    ),
                    BookSearchHit(
                      locator: BookLocator(chapter: 2, block: 1, offset: 0),
                      length: 5,
                      chapter: 'Chapter 3',
                      snippet: 'Words of chapter 3, part 0.',
                      matchStart: 0,
                      matchEnd: 5,
                    ),
                  ],
                ),
          );

          final searchButton = find.byKey(const ValueKey('reader_search'));
          expect(searchButton, findsOneWidget);
          expect(
            tester.widget<QuarkBarIconButton>(searchButton).tooltip,
            'Search in book',
          );

          await tester.tap(searchButton);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('book_search_panel')),
            findsOneWidget,
          );

          await tester.enterText(
            find.byKey(const ValueKey('book_search_field')),
            'Words',
          );
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();

          expect(find.text('2 matches'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('book_search_result_0')),
            findsOneWidget,
          );

          // Tap first match: panel closes, jumps to Chapter 2, shows Back chip & stepper.
          await tester.tap(find.byKey(const ValueKey('book_search_result_0')));
          await tester.pumpAndSettle();

          expect(find.byKey(const ValueKey('book_search_panel')), findsNothing);
          expect(
            find.byKey(const ValueKey('book_search_stepper')),
            findsOneWidget,
          );
          expect(find.text('1 of 2'), findsOneWidget);
          expect(find.byKey(const ValueKey('book_back')), findsOneWidget);
          expect(find.text('Back to Chapter 1'), findsOneWidget);
          expect(find.textContaining('Words of chapter 2'), findsWidgets);

          // Step Next without reopening the list.
          await tester.tap(find.byKey(const ValueKey('book_search_next')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('book_search_panel')), findsNothing);
          expect(find.text('2 of 2'), findsOneWidget);
          expect(find.textContaining('Words of chapter 3'), findsWidgets);

          // Step Next again wraps back to 1 of 2.
          await tester.tap(find.byKey(const ValueKey('book_search_next')));
          await tester.pumpAndSettle();
          expect(find.text('1 of 2'), findsOneWidget);

          // Back chip returns to Chapter 1.
          await tester.tap(find.byKey(const ValueKey('book_back')));
          await tester.pumpAndSettle();
          expect(find.textContaining('Words of chapter 1'), findsWidgets);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets('renders no-matches and error states cleanly ($label)', (
        tester,
      ) async {
        var shouldFail = false;
        await pumpReader(
          tester,
          size: size,
          searchBook: (_, query, {serial, cursor}) async {
            if (shouldFail) throw const ApiException(500);
            return const BookSearchPage(hits: []);
          },
        );

        await tester.tap(find.byKey(const ValueKey('reader_search')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('book_search_field')),
          'nothing',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('book_search_empty')), findsOneWidget);
        expect(find.text('No matches'), findsOneWidget);
        expect(tester.takeException(), isNull);

        shouldFail = true;
        await tester.enterText(
          find.byKey(const ValueKey('book_search_field')),
          'broken',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('book_search_error')), findsOneWidget);
        expect(find.byKey(const ValueKey('book_search_retry')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Bookmarks, highlights, and notes (#4870)', () {
    Offset wordCenter(WidgetTester tester, String word) {
      final blockFinder = find.byKey(const ValueKey('book_block_0_1'));
      final paragraph = tester
          .renderObjectList<RenderParagraph>(
            find.descendant(of: blockFinder, matching: find.byType(RichText)),
          )
          .first;
      final plain = paragraph.text.toPlainText();
      final index = plain.indexOf(word);
      expect(index, greaterThanOrEqualTo(0));
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: index, extentOffset: index + word.length),
      );
      final box = boxes.first;
      return paragraph.localToGlobal(
        Offset((box.left + box.right) / 2, (box.top + box.bottom) / 2),
      );
    }

    testWidgets(
      'Bookmark bar button marks and removes the mark from the current page with a corner ribbon',
      (tester) async {
        final saved = <ReadingAnnotation>[];
        final deleted = <String>[];
        await pumpReader(
          tester,
          size: const Size(360, 640),
          saveAnnotation: (annotation) async {
            saved.add(annotation);
            return annotation;
          },
          deleteAnnotation: (id) async => deleted.add(id),
        );

        final bookmarkButton = find.byKey(const ValueKey('reader_bookmark'));
        expect(bookmarkButton, findsOneWidget);
        expect(find.byTooltip('Bookmark this page'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('book_bookmark_ribbon')),
          findsNothing,
        );

        await tester.tap(bookmarkButton);
        await tester.pumpAndSettle();
        expect(saved, hasLength(1));
        expect(saved.single.kind, ReadingAnnotationKind.bookmark);
        expect(
          find.byKey(const ValueKey('book_bookmark_ribbon')),
          findsOneWidget,
        );

        await tester.tap(bookmarkButton);
        await tester.pumpAndSettle();
        expect(deleted, [saved.single.id]);
        expect(
          find.byKey(const ValueKey('book_bookmark_ribbon')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Highlight, recolor, add note with margin marker, and remove from the edit menu at 360dp',
      (tester) async {
        final saved = <ReadingAnnotation>[];
        final deleted = <String>[];
        await pumpReader(
          tester,
          size: const Size(360, 640),
          saveAnnotation: (annotation) async {
            saved.add(annotation);
            return annotation;
          },
          deleteAnnotation: (id) async => deleted.add(id),
        );

        // Select "chapter" and tap Highlight.
        final target = wordCenter(tester, 'chapter');
        await tester.longPressAt(target);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('book_selection_action_highlight')),
        );
        await tester.pumpAndSettle();
        expect(saved, hasLength(1));
        final id = saved.single.id;
        expect(saved.single.color, BookHighlightColor.yellow);

        // Tap the highlighted word: edit menu opens on screen without hiding
        // the top bar.
        await tester.tapAt(target);
        await tester.pumpAndSettle();
        final editMenu = find.byKey(const ValueKey('book_highlight_menu'));
        expect(editMenu, findsOneWidget);
        expect(find.byType(AppBar), findsOneWidget);
        final menuRect = tester.getRect(editMenu);
        expect(menuRect.left, greaterThanOrEqualTo(0));
        expect(menuRect.right, lessThanOrEqualTo(360));

        // Recolor to green.
        await tester.tap(
          find.byKey(const ValueKey('book_highlight_color_green')),
        );
        await tester.pumpAndSettle();
        expect(saved.last.color, BookHighlightColor.green);

        // Tap Note, type a note, save -> margin marker appears.
        await tester.tap(
          find.byKey(const ValueKey('book_highlight_action_note')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('book_note_field')),
          'Key detail',
        );
        await tester.tap(find.byKey(const ValueKey('book_note_save')));
        await tester.pumpAndSettle();
        expect(saved.last.note, 'Key detail');
        expect(find.byKey(ValueKey('book_note_marker_$id')), findsOneWidget);

        // Tap highlight again and remove it.
        await tester.tapAt(target);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('book_highlight_action_remove')),
        );
        await tester.pumpAndSettle();
        expect(deleted, [id]);
        expect(find.byKey(ValueKey('book_note_marker_$id')), findsNothing);
      },
    );

    testWidgets(
      'surfaces Errors.message when saving a highlight fails after retries',
      (tester) async {
        await pumpReader(
          tester,
          size: const Size(360, 640),
          saveAnnotation: (_) => Future.error(const ApiException(500)),
        );

        await tester.longPressAt(wordCenter(tester, 'chapter'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('book_selection_action_highlight')),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(
            Errors.message(const ApiException(500), 'save your highlight'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('Notebook and export (#4871)', () {
    const manifestWithAuthors = BookManifest(
      title: 'Treasure Island',
      authors: ['Robert Louis Stevenson'],
      chapterSizes: [100, 100, 100],
      contents: [
        BookContentsEntry(title: 'The Old Sea-dog', chapter: 0),
        BookContentsEntry(title: 'Black Dog', chapter: 1),
        BookContentsEntry(title: 'The Black Spot', chapter: 2),
      ],
    );

    final bookmarkCh1 = ReadingAnnotation(
      id: 'bm-ch1',
      relPath: 'books/treasure-island.epub',
      kind: ReadingAnnotationKind.bookmark,
      startLocator: ReadingState.encodeBookLocator(
        const BookLocator(chapter: 0, block: 1, offset: 0),
      ),
      progress: 0.05,
      excerpt: 'Words of chapter 1, part 0.',
      note: 'Opening bookmark note',
    );

    final highlightCh3 = ReadingAnnotation(
      id: 'hl-ch3',
      relPath: 'books/treasure-island.epub',
      kind: ReadingAnnotationKind.highlight,
      startLocator: ReadingState.encodeBookLocator(
        const BookLocator(chapter: 2, block: 1, offset: 0),
      ),
      endLocator: ReadingState.encodeBookLocator(
        const BookLocator(chapter: 2, block: 1, offset: 26),
      ),
      progress: 0.72,
      excerpt: 'Words of chapter 3, part 0.',
      color: BookHighlightColor.green,
    );

    // #5454: the Books page's Notes tab opens a book this way.
    testWidgets('a book opened at its notebook shows it with the marks', (
      tester,
    ) async {
      final (:router, :controller) = await pumpReader(
        tester,
        size: const Size(1280, 800),
        manifest: () async => manifestWithAuthors,
        initialAnnotations: [bookmarkCh1, highlightCh3],
        openNotebook: true,
      );

      expect(controller.notebookOpen, isTrue);
      expect(find.byKey(const ValueKey('book_notebook_panel')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book_notebook_entry_hl-ch3')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('book_notebook_close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('book_notebook_panel')), findsNothing);
      expect(router, isNotNull);
    });

    testWidgets(
      'jumping from the notebook opens the mark and shows the Back chip',
      (tester) async {
        await pumpReader(
          tester,
          size: const Size(1280, 800),
          manifest: () async => manifestWithAuthors,
          initialAnnotations: [bookmarkCh1, highlightCh3],
        );

        await tester.tap(find.byKey(const ValueKey('reader_notebook')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('book_notebook_panel')),
          findsOneWidget,
        );
        expect(find.text('The Old Sea-dog'), findsOneWidget);
        expect(find.text('The Black Spot'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('book_notebook_entry_hl-ch3')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('book_notebook_panel')), findsNothing);
        expect(find.text('Back to The Old Sea-dog'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('book_back')));
        await tester.pumpAndSettle();
        expect(find.text('Back to The Old Sea-dog'), findsNothing);
      },
    );

    testWidgets(
      'edits a note in place and removes a mark from the notebook on a phone',
      (tester) async {
        final saved = <ReadingAnnotation>[];
        final deleted = <String>[];
        await pumpReader(
          tester,
          size: const Size(360, 640),
          manifest: () async => manifestWithAuthors,
          initialAnnotations: [bookmarkCh1, highlightCh3],
          saveAnnotation: (a) async {
            saved.add(a);
            return a;
          },
          deleteAnnotation: (id) async => deleted.add(id),
        );

        await tester.tap(find.byKey(const ValueKey('reader_notebook')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Edit note in place on bookmarkCh1.
        await tester.tap(
          find.byKey(const ValueKey('book_notebook_edit_bm-ch1')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('book_notebook_note_field_bm-ch1')),
          'Updated bookmark thought',
        );
        final saveNoteButton = find.byKey(
          const ValueKey('book_notebook_note_save_bm-ch1'),
        );
        await tester.ensureVisible(saveNoteButton);
        await tester.pumpAndSettle();
        await tester.tap(saveNoteButton);
        await tester.pumpAndSettle();

        expect(saved.last.id, 'bm-ch1');
        expect(saved.last.note, 'Updated bookmark thought');
        expect(find.text('Updated bookmark thought'), findsOneWidget);

        // Remove bookmarkCh1.
        final removeButton = find.byKey(
          const ValueKey('book_notebook_remove_bm-ch1'),
        );
        await tester.ensureVisible(removeButton);
        await tester.pumpAndSettle();
        await tester.tap(removeButton);
        await tester.pumpAndSettle();

        expect(deleted, ['bm-ch1']);
        expect(
          find.byKey(const ValueKey('book_notebook_entry_bm-ch1')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Copy all puts the exported Markdown on the clipboard and Save as a file '
      'writes <book title> - notes.md into the chosen Files folder',
      (tester) async {
        String? clipboardText;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardText = (call.arguments as Map)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        final uploaded =
            <({String folder, String name, String content, bool keepBoth})>[];
        await pumpReader(
          tester,
          size: const Size(1280, 800),
          manifest: () async => manifestWithAuthors,
          initialAnnotations: [bookmarkCh1, highlightCh3],
          listFiles: (path) async {
            if (path.isEmpty) {
              return [
                const FileNode(
                  name: 'Reading Notes',
                  size: 0,
                  isDir: true,
                  deviceName: 'Internal',
                  devicePath: '',
                  deviceSerial: '',
                  dirPath: '',
                  fileType: 'folder',
                ),
              ];
            }
            return const [];
          },
          uploadBytes:
              (
                folder,
                name,
                bytes, {
                serial,
                overwrite = false,
                keepBoth = false,
              }) async {
                uploaded.add((
                  folder: folder,
                  name: name,
                  content: utf8.decode(bytes),
                  keepBoth: keepBoth,
                ));
                return ['/$folder/$name'];
              },
        );

        await tester.tap(find.byKey(const ValueKey('reader_notebook')));
        await tester.pumpAndSettle();

        // Copy all puts the exact exported Markdown on the clipboard.
        await tester.tap(find.byKey(const ValueKey('book_notebook_copy_all')));
        await tester.pumpAndSettle();
        expect(clipboardText, isNotNull);
        expect(clipboardText, contains('# Treasure Island'));
        expect(clipboardText, contains('By Robert Louis Stevenson'));
        expect(clipboardText, contains('## The Old Sea-dog'));
        expect(clipboardText, contains('Opening bookmark note'));
        expect(clipboardText, contains('## The Black Spot'));
        expect(clipboardText, contains('*Green highlight*'));

        // Save as a file opens the folder picker, drills into Reading Notes,
        // and writes the exact same Markdown to "Treasure Island - notes.md".
        await tester.tap(find.byKey(const ValueKey('book_notebook_save_file')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('folder_picker_row__Reading Notes')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('folder_picker_select')));
        await tester.pumpAndSettle();

        expect(uploaded, hasLength(1));
        expect(uploaded.single.folder, 'Reading Notes');
        expect(uploaded.single.name, 'Treasure Island - notes.md');
        expect(uploaded.single.keepBoth, isTrue);
        expect(uploaded.single.content, clipboardText);
        // Advance past the queued "Copied to clipboard" snackbar.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(
          find.text('Saved as Treasure Island - notes.md'),
          findsOneWidget,
        );
      },
    );
  });

  group('Progress footer (#4851)', () {
    final aa = find.byKey(const ValueKey('reader_settings'));
    final footer = find.byKey(const ValueKey('book_footer'));
    final footerText = find.byKey(const ValueKey('book_footer_text'));

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets('tapping the footer cycles through every choice on $label', (
        tester,
      ) async {
        final kept = <ReaderSettings?>[];
        final fixedNow = DateTime(2026, 12, 17, 21, 42);
        await pumpReader(tester, size: size, clock: () => fixedNow, kept: kept);

        expect(footer, findsOneWidget);
        expect(tester.widget<Text>(footerText).data, startsWith('Page 1 of '));

        // Tap -> Percent
        await tester.tap(footer);
        await tester.pumpAndSettle();
        expect(kept.last?.progressDisplay, BookProgressDisplay.percent);
        expect(find.text('0%'), findsOneWidget);

        // Tap -> Time left in chapter
        await tester.tap(footer);
        await tester.pumpAndSettle();
        expect(kept.last?.progressDisplay, BookProgressDisplay.chapterTimeLeft);
        expect(
          tester.widget<Text>(footerText).data,
          endsWith('left in chapter'),
        );

        // Tap -> Time left in book
        await tester.tap(footer);
        await tester.pumpAndSettle();
        expect(kept.last?.progressDisplay, BookProgressDisplay.bookTimeLeft);
        expect(tester.widget<Text>(footerText).data, endsWith('left in book'));

        // Tap -> Clock
        await tester.tap(footer);
        await tester.pumpAndSettle();
        expect(kept.last?.progressDisplay, BookProgressDisplay.clock);
        expect(find.text('9:42 PM'), findsOneWidget);

        // Tap -> Nothing
        await tester.tap(footer);
        await tester.pumpAndSettle();
        expect(kept.last?.progressDisplay, BookProgressDisplay.none);
        expect(footerText, findsNothing);

        // Tap -> cycles back to Page in book
        await tester.tap(footer);
        await tester.pumpAndSettle();
        expect(kept.last?.progressDisplay, BookProgressDisplay.page);
        expect(tester.widget<Text>(footerText).data, startsWith('Page 1 of '));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Aa panel Progress section picks any choice including back '
        'from Nothing', (tester) async {
      final kept = <ReaderSettings?>[];
      await pumpReader(
        tester,
        clock: () => DateTime(2026, 12, 17, 21, 42),
        kept: kept,
      );

      await tester.tap(aa);
      await tester.pumpAndSettle();

      Future<void> pick(BookProgressDisplay display) async {
        final button = find.byKey(ValueKey('reader_progress_${display.name}'));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await pick(BookProgressDisplay.none);
      expect(kept.last?.progressDisplay, BookProgressDisplay.none);
      expect(footerText, findsNothing);

      await pick(BookProgressDisplay.clock);
      expect(kept.last?.progressDisplay, BookProgressDisplay.clock);
      expect(find.text('9:42 PM'), findsOneWidget);

      await pick(BookProgressDisplay.percent);
      expect(kept.last?.progressDisplay, BookProgressDisplay.percent);
      expect(find.text('0%'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('clock footer updates at the minute boundary and matches page '
        'palette', (tester) async {
      var now = DateTime(2026, 12, 17, 21, 42, 45);
      await pumpReader(
        tester,
        clock: () => now,
        stored: const ReaderSettings(
          pageColor: 'sepia',
          progressDisplay: BookProgressDisplay.clock,
        ),
      );
      expect(find.text('9:42 PM'), findsOneWidget);
      expect(
        QuarkTokens.of(tester.element(footer)).background,
        QuarkReaderPalettes.standard.sepia.page,
      );

      now = DateTime(2026, 12, 17, 21, 43, 0);
      await tester.pump(const Duration(seconds: 15));
      expect(find.text('9:43 PM'), findsOneWidget);
    });
  });

  group('Auto-advance (#4915)', () {
    final topBarButton = find.byKey(const ValueKey('reader_auto_advance'));
    final aaButton = find.byKey(const ValueKey('reader_settings'));
    final controlsBar = find.byKey(const ValueKey('book_auto_advance_bar'));
    final slowerButton = find.byKey(const ValueKey('book_auto_advance_slower'));
    final fasterButton = find.byKey(const ValueKey('book_auto_advance_faster'));
    final pauseResumeButton = find.byKey(
      const ValueKey('book_auto_advance_pause_resume'),
    );
    final stopButton = find.byKey(const ValueKey('book_auto_advance_stop'));
    final countdownLine = find.byKey(
      const ValueKey('book_auto_advance_countdown'),
    );

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets('starts from top bar, shows countdown line and controls, '
          'and pauses/resumes on page tap on $label', (tester) async {
        var now = DateTime(2026, 12, 17, 20, 0);
        final wakelock = <bool>[];
        await pumpReader(
          tester,
          size: size,
          clock: () => now,
          wakelockEvents: wakelock,
          // Only hands-free reading holds the screen here.
          stored: const ReaderSettings(keepScreenOn: false),
        );

        expect(topBarButton, findsOneWidget);
        expect(controlsBar, findsNothing);
        expect(countdownLine, findsNothing);

        // Start from top bar action.
        await tester.tap(topBarButton);
        await tester.pump();
        expect(controlsBar, findsOneWidget);
        expect(countdownLine, findsOneWidget);
        expect(find.text('250 wpm'), findsOneWidget);
        expect(wakelock, [true]);
        expect(tester.takeException(), isNull);

        // Adjust speed faster and slower from on-screen controls.
        await tester.tap(fasterButton);
        await tester.pump();
        expect(find.text('275 wpm'), findsOneWidget);

        await tester.tap(slowerButton);
        await tester.pump();
        expect(find.text('250 wpm'), findsOneWidget);

        // Touching the page pauses auto-advance; touching again resumes.
        final pageView = find.byType(QuarkBookView);
        final pageTop =
            tester.getRect(pageView).topCenter + const Offset(0, 48);
        await tester.tapAt(pageTop);
        await tester.pump();
        expect(wakelock, [true, false]);
        expect(tester.widget<IconButton>(pauseResumeButton).tooltip, 'Resume');

        await tester.tapAt(pageTop);
        await tester.pump();
        expect(wakelock, [true, false, true]);
        expect(tester.widget<IconButton>(pauseResumeButton).tooltip, 'Pause');

        // Stop closes the floating bar and countdown line.
        await tester.tap(stopButton);
        await tester.pump();
        expect(controlsBar, findsNothing);
        expect(countdownLine, findsNothing);
        expect(wakelock, [true, false, true, false]);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('starts from Aa panel Page turning section and persists '
        'Stop at chapter end', (tester) async {
      var now = DateTime(2026, 12, 17, 20, 0);
      final kept = <ReaderSettings?>[];
      final wakelock = <bool>[];
      await pumpReader(
        tester,
        clock: () => now,
        kept: kept,
        wakelockEvents: wakelock,
        // Only hands-free reading holds the screen here.
        stored: const ReaderSettings(keepScreenOn: false),
      );

      await tester.tap(aaButton);
      await tester.pumpAndSettle();

      final chapterEndSwitch = find.byKey(
        const ValueKey('reader_stop_at_chapter_end'),
      );
      await tester.ensureVisible(chapterEndSwitch);
      await tester.pumpAndSettle();
      await tester.tap(chapterEndSwitch);
      await tester.pumpAndSettle();
      expect(kept.last?.stopAtChapterEnd, isTrue);

      final startToggle = find.byKey(
        const ValueKey('reader_auto_advance_toggle'),
      );
      await tester.ensureVisible(startToggle);
      await tester.pumpAndSettle();
      await tester.tap(startToggle);
      await tester.pump();

      expect(controlsBar, findsOneWidget);
      expect(countdownLine, findsOneWidget);
      expect(wakelock, [true]);

      // Advance clock past the page turn duration -> stops at chapter 0 end
      // because Stop at chapter end is enabled (chapter 0 is 1 page).
      now = now.add(const Duration(seconds: 30));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(controlsBar, findsNothing);
      expect(wakelock, [true, false]);
    });

    testWidgets('countdown line advances and turns the page automatically', (
      tester,
    ) async {
      var now = DateTime(2026, 12, 17, 20, 0);
      final wakelock = <bool>[];
      await pumpReader(
        tester,
        size: const Size(360, 640),
        clock: () => now,
        wakelockEvents: wakelock,
        // Only hands-free reading holds the screen here.
        stored: const ReaderSettings(keepScreenOn: false),
      );

      expect(find.text('Chapter 1'), findsOneWidget);
      await tester.tap(topBarButton);
      await tester.pump();

      // Advance partway through the turn and confirm countdown line moves.
      now = now.add(const Duration(seconds: 2));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      final midValue =
          tester.widget<LinearProgressIndicator>(countdownLine).value ?? 0;
      expect(midValue, greaterThan(0));

      // Advance past the turn duration -> turns from Chapter 1 to Chapter 2.
      now = now.add(const Duration(seconds: 30));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Chapter 2'), findsOneWidget);

      await tester.tap(stopButton);
      await tester.pump();
    });
  });

  group('Page turning choices (#4864)', () {
    final aaButton = find.byKey(const ValueKey('reader_settings'));

    Future<void> tapInPanel(WidgetTester tester, String key) async {
      final finder = find.byKey(ValueKey(key));
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    testWidgets('switching to Scrolling keeps the place and hides the '
        'choices only pages have', (tester) async {
      final kept = <ReaderSettings?>[];
      final (router: _, :controller) = await pumpReader(tester, kept: kept);
      final place = controller.currentLocator;
      expect(
        tester.widget<QuarkBookView>(find.byType(QuarkBookView)).mode,
        BookReadingMode.paged,
      );

      await tester.tap(aaButton);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('reader_tap_layout_standard')),
        findsOneWidget,
      );
      await tapInPanel(tester, 'reader_mode_scrolling');

      expect(kept.last?.readingMode, BookReadingMode.scrolling);
      expect(
        tester.widget<QuarkBookView>(find.byType(QuarkBookView)).mode,
        BookReadingMode.scrolling,
      );
      expect(controller.currentLocator, place);
      expect(
        find.byKey(const ValueKey('reader_tap_layout_standard')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('reader_page_animation_slide')),
        findsNothing,
      );
    });

    testWidgets('picking Left-handed redraws the tap areas and the page '
        'turns that way; the middle still shows the bars', (tester) async {
      final kept = <ReaderSettings?>[];
      final (router: _, :controller) = await pumpReader(
        tester,
        kept: kept,
        size: const Size(1280, 800),
      );
      await tester.tap(aaButton);
      await tester.pumpAndSettle();
      await tapInPanel(tester, 'reader_tap_layout_leftHanded');

      expect(kept.last?.tapLayout, ReaderTapLayout.leftHanded);
      expect(
        tester.widget<QuarkBookView>(find.byType(QuarkBookView)).tapLayout,
        ReaderTapLayout.leftHanded,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('reader_tap_diagram_left')),
          matching: find.text('Next'),
        ),
        findsOneWidget,
      );

      await tester.tap(aaButton);
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byType(QuarkBookView));
      final start = controller.currentLocator;
      // The left side now goes forward.
      await tester.tapAt(Offset(rect.left + 20, rect.center.dy));
      await tester.pumpAndSettle();
      expect(controller.currentLocator, isNot(start));
      // The middle hides the bars and turns nothing.
      final before = controller.currentLocator;
      await tester.tapAt(Offset(rect.center.dx, rect.bottom - 60));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      expect(controller.currentLocator, before);
    });

    testWidgets('under reduced motion the panel shows None and says why', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await pumpReader(tester);
      await tester.tap(aaButton);
      await tester.pumpAndSettle();
      final note = find.byKey(
        const ValueKey('reader_page_animation_reduced_note'),
      );
      await tester.ensureVisible(note);
      expect(note, findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('reader_page_animation_none')),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets('the volume buttons turn pages once turned on', (tester) async {
      final (router: _, :controller) = await pumpReader(
        tester,
        stored: const ReaderSettings(volumeKeysTurnPages: true),
      );
      final start = controller.currentLocator;
      final handled = await simulateKeyDownEvent(
        LogicalKeyboardKey.audioVolumeDown,
      );
      await simulateKeyUpEvent(LogicalKeyboardKey.audioVolumeDown);
      await tester.pumpAndSettle();
      expect(handled, isTrue, reason: 'the volume does not change too');
      expect(controller.currentLocator, isNot(start));

      await simulateKeyDownEvent(LogicalKeyboardKey.audioVolumeUp);
      await simulateKeyUpEvent(LogicalKeyboardKey.audioVolumeUp);
      await tester.pumpAndSettle();
      expect(controller.currentLocator, start);
    });

    testWidgets('the screen stays on and is held upright while the book is '
        'open', (tester) async {
      final wakelock = <bool>[];
      final orientations = <List<DeviceOrientation>>[];
      await pumpReader(
        tester,
        wakelockEvents: wakelock,
        orientationCalls: orientations,
        stored: const ReaderSettings(rotationLock: ReaderRotationLock.portrait),
      );
      expect(wakelock, [true]);
      expect(orientations.last, [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    });
  });

  group('reading ruler (#4913)', () {
    for (final size in [const Size(360, 640), const Size(1280, 800)]) {
      final label = size.width < 600 ? 'phone' : 'desktop';
      testWidgets('enables, configures, and resets from Comfort ($label)', (
        tester,
      ) async {
        final kept = <ReaderSettings?>[];
        await pumpReader(tester, size: size, kept: kept);

        await tester.tap(find.byKey(const ValueKey('reader_settings')));
        await tester.pumpAndSettle();

        final rulerSwitch = find.byKey(const ValueKey('reader_ruler'));
        await tester.ensureVisible(rulerSwitch);
        await tester.pumpAndSettle();
        await tester.tap(rulerSwitch);
        await tester.pumpAndSettle();

        expect(find.byType(QuarkReadingRuler), findsOneWidget);
        expect(kept.last?.readingRuler.enabled, isTrue);

        final dimmedButton = find.byKey(
          const ValueKey('reader_ruler_style_dimmed'),
        );
        await tester.ensureVisible(dimmedButton);
        await tester.pumpAndSettle();
        await tester.tap(dimmedButton);
        await tester.pumpAndSettle();
        expect(kept.last?.readingRuler.style, ReadingRulerStyle.dimmed);

        final twoLines = find.byKey(const ValueKey('reader_ruler_lines_2'));
        await tester.ensureVisible(twoLines);
        await tester.pumpAndSettle();
        await tester.tap(twoLines);
        await tester.pumpAndSettle();
        expect(kept.last?.readingRuler.lines, 2);

        final reset = find.byKey(const ValueKey('reader_reset'));
        await tester.ensureVisible(reset);
        await tester.pumpAndSettle();
        await tester.tap(reset);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader_reset_confirm')));
        await tester.pumpAndSettle();

        expect(kept.last, isNull);
        expect(find.byType(QuarkReadingRuler), findsNothing);
      });
    }
  });

  group('Screen reader (#4914)', () {
    const withContents = BookManifest(
      title: 'Treasure Island',
      chapterSizes: [100, 100, 100],
      contents: [
        BookContentsEntry(title: 'The Old Sea-dog', chapter: 0),
        BookContentsEntry(title: 'Black Dog', chapter: 1),
        BookContentsEntry(title: 'The Black Spot', chapter: 2),
      ],
    );

    List<String> captureAnnouncements() {
      final messages = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, (
            message,
          ) async {
            if (message is Map<Object?, Object?> &&
                message['type'] == 'announce') {
              final data = message['data'];
              if (data is Map<Object?, Object?> && data['message'] is String) {
                messages.add(data['message']! as String);
              }
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockDecodedMessageHandler<dynamic>(
              SystemChannels.accessibility,
              null,
            ),
      );
      return messages;
    }

    testWidgets(
      'opening a book announces its title and where the reader is, from start or mid-book',
      (tester) async {
        final announcements = captureAnnouncements();
        await pumpReader(tester, manifest: () async => withContents);
        expect(announcements, contains('Treasure Island, The Old Sea-dog, 0%'));

        announcements.clear();
        await pumpReader(
          tester,
          manifest: () async => withContents,
          state: ReadingState(
            locator: ReadingState.encodeBookLocator(
              const BookLocator(chapter: 2),
            ),
          ),
          settle: false,
        );
        expect(announcements, contains('Treasure Island, The Black Spot, 67%'));
      },
    );

    testWidgets(
      'jumping via contents, scrubber, in-book link, and Back chip announces where it landed',
      (tester) async {
        final announcements = captureAnnouncements();
        await pumpReader(
          tester,
          manifest: () async => withContents,
          settle: false,
          chapter: (index) => [
            ..._chapter(index),
            if (index == 0)
              const QuarkDocumentParagraph(
                runs: [
                  QuarkDocumentRun(
                    text: 'Jump to spot',
                    locator: QuarkDocumentLocator(spine: 2),
                    linkIndex: 0,
                  ),
                ],
                characters: 12,
              ),
          ],
        );
        announcements.clear();

        // Jump via Contents to chapter 2 ("Black Dog").
        await tester.tap(find.byKey(const ValueKey('reader_contents')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('book_contents_entry_1')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(announcements.last, 'Moved to Black Dog, 33%');

        // Jump via Scrubber Next chapter to chapter 3 ("The Black Spot").
        await tester.tap(find.byKey(const ValueKey('book_scrubber_next')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(announcements.last, 'Moved to The Black Spot, 67%');

        // Return via Back chip to chapter 2 ("Black Dog").
        await tester.tap(find.byKey(const ValueKey('book_back')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(announcements.last, 'Back to Black Dog, 33%');

        // Return again via Back chip to chapter 1 ("The Old Sea-dog").
        await tester.tap(find.byKey(const ValueKey('book_back')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(announcements.last, 'Back to The Old Sea-dog, 0%');

        // Jump via in-book link to chapter 3 ("The Black Spot").
        await tester.tap(find.byKey(const ValueKey('book_link_0_0')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(announcements.last, 'Moved to The Black Spot, 67%');
      },
    );

    testWidgets(
      'bars stay visible with a screen reader, reappear if already hidden, and label every action',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpReader(tester, manifest: () async => withContents);
        final view = find.byType(QuarkBookView);

        // Hide the bars while screen reader is off.
        await tester.tapAt(tester.getCenter(view));
        await tester.pumpAndSettle();
        expect(menu, findsNothing);

        // Turning on a screen reader brings the bars and scrubber back.
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(accessibleNavigation: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await tester.pumpAndSettle();
        expect(menu, findsOneWidget);
        expect(find.byType(QuarkBookScrubber), findsOneWidget);
        expect(
          find.byKey(const ValueKey('book_page_previous')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('book_page_next')), findsOneWidget);

        // Tapping the page does not hide them.
        await tester.tapAt(tester.getCenter(view));
        await tester.pumpAndSettle();
        expect(menu, findsOneWidget);
        expect(find.byType(QuarkBookScrubber), findsOneWidget);

        // Every bar action has a clear semantic label or tooltip.
        String spoken(Finder finder) {
          final data = tester.getSemantics(finder).getSemanticsData();
          return data.label.isNotEmpty ? data.label : data.tooltip;
        }

        expect(spoken(find.byType(BackButton)), isNotEmpty);
        expect(
          spoken(find.byKey(const ValueKey('reader_contents'))),
          'Contents',
        );
        expect(
          spoken(find.byKey(const ValueKey('reader_settings'))),
          'Text and page',
        );
        expect(spoken(menu), 'More');
        expect(
          spoken(find.byKey(const ValueKey('book_page_previous'))),
          'Previous page',
        );
        expect(
          spoken(find.byKey(const ValueKey('book_page_next'))),
          'Next page',
        );
        expect(
          spoken(find.byKey(const ValueKey('book_scrubber_previous'))),
          'Previous chapter',
        );
        expect(
          spoken(find.byKey(const ValueKey('book_scrubber'))),
          'Place in the book',
        );
        expect(
          spoken(find.byKey(const ValueKey('book_scrubber_next'))),
          'Next chapter',
        );
        semantics.dispose();
      },
    );
  });

  group('reading tips (#4916)', () {
    final overlay = find.byKey(const ValueKey('reader_tips_overlay'));
    final aa = find.byKey(const ValueKey('reader_settings'));
    final showTips = find.byKey(const ValueKey('reader_show_tips'));

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets('shown once on first open, not the second time, and shown '
          'again from the Aa panel on $label', (tester) async {
        var seen = false;
        await pumpReader(
          tester,
          size: size,
          tipsSeen: seen,
          onSaveTipsSeen: (value) => seen = value,
        );

        expect(overlay, findsOneWidget);
        expect(find.text(QuarkReaderTips.defaultBackLabel), findsOneWidget);
        expect(find.text(QuarkReaderTips.defaultMenuLabel), findsOneWidget);
        expect(find.text(QuarkReaderTips.defaultForwardLabel), findsOneWidget);
        expect(
          find.text(QuarkReaderTips.defaultAppearanceCalloutLabel),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // One tap anywhere dismisses it without hiding the top bar.
        await tester.tap(overlay);
        await tester.pumpAndSettle();
        expect(overlay, findsNothing);
        expect(seen, isTrue);
        expect(menu, findsOneWidget);

        // Reopening the reader does not show the overlay again automatically.
        await pumpReader(
          tester,
          size: size,
          tipsSeen: seen,
          onSaveTipsSeen: (value) => seen = value,
        );
        expect(overlay, findsNothing);

        // Show reading tips in the Aa panel closes the panel and shows it again.
        await tester.tap(aa);
        await tester.pumpAndSettle();
        await tester.ensureVisible(showTips);
        await tester.pumpAndSettle();
        await tester.tap(showTips);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('reader_settings_panel')),
          findsNothing,
        );
        expect(overlay, findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(overlay);
        await tester.pumpAndSettle();
        expect(overlay, findsNothing);
      });
    }

    testWidgets('reflects the reader\'s left-handed tap layout', (
      tester,
    ) async {
      await pumpReader(
        tester,
        tipsSeen: false,
        stored: const ReaderSettings(tapLayout: ReaderTapLayout.leftHanded),
      );

      expect(overlay, findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('reader_tips_area_left')),
          matching: find.text(QuarkReaderTips.defaultForwardLabel),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('reader_tips_area_right')),
          matching: find.text(QuarkReaderTips.defaultBackLabel),
        ),
        findsOneWidget,
      );
    });

    testWidgets('screen reader suppresses overlay and announces once', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      var seen = false;
      await pumpReader(
        tester,
        tipsSeen: false,
        onSaveTipsSeen: (value) => seen = value,
      );

      expect(overlay, findsNothing);
      expect(seen, isTrue);
      final tipAnnouncements = tester
          .takeAnnouncements()
          .where((a) => a.message == QuarkReaderTips.announcementFor())
          .toList();
      expect(tipAnnouncements, hasLength(1));

      // Rebuilding does not announce a second time.
      await tester.pump();
      expect(tester.takeAnnouncements(), isEmpty);
    });
  });

  group('Last page and finishing (#4978)', () {
    final finishButton = find.byKey(const ValueKey('book_end_finish'));
    final backButton = find.byKey(const ValueKey('book_end_back'));

    for (final (label, size) in [
      ('a phone', const Size(360, 640)),
      ('a desktop', const Size(1280, 800)),
    ]) {
      testWidgets(
        'shows end panel on $label, Mark as finished calls setFinished and '
        'hides itself, and Back to Books goes to /books',
        (tester) async {
          final finishedCalls = <({Book book, bool finished})>[];
          final result = await pumpReader(
            tester,
            size: size,
            state: ReadingState(
              locator: ReadingState.encodeBookLocator(
                const BookLocator(chapter: 2),
              ),
            ),
            settle: false,
            finishedCalls: finishedCalls,
          );

          await tester.scrollUntilVisible(
            backButton,
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(finishButton);
          await tester.pump();
          expect(find.text("You've reached the end"), findsOneWidget);
          expect(finishButton, findsOneWidget);
          expect(backButton, findsOneWidget);

          await tester.tap(finishButton);
          await tester.pump();
          await tester.pump();

          expect(finishedCalls, hasLength(1));
          expect(finishedCalls.single.book.path, 'books/treasure-island.epub');
          expect(finishedCalls.single.finished, isTrue);
          expect(finishButton, findsNothing);
          expect(backButton, findsOneWidget);

          await tester.ensureVisible(backButton);
          await tester.pump();
          await tester.tap(backButton);
          await tester.pumpAndSettle();
          expect(
            result.router.routeInformationProvider.value.uri.path,
            AppRoutes.books,
          );
          expect(find.text('books page'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('hides Mark as finished when the book is already finished', (
      tester,
    ) async {
      await pumpReader(
        tester,
        state: ReadingState(
          locator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 2),
          ),
          progress: 1.0,
          finished: true,
        ),
        settle: false,
      );

      await tester.scrollUntilVisible(
        backButton,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text("You've reached the end"), findsOneWidget);
      expect(finishButton, findsNothing);
      expect(backButton, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'scrolling to the last page saves progress 1.0 and hides Mark as '
      'finished',
      (tester) async {
        final saved =
            <({String locator, double progress, String? deviceName})>[];
        await pumpReader(
          tester,
          state: ReadingState(
            locator: ReadingState.encodeBookLocator(
              const BookLocator(chapter: 1),
            ),
          ),
          settle: false,
          saved: saved,
          readingMode: BookReadingMode.scrolling,
        );

        await tester.scrollUntilVisible(
          backButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        // Wait for scroll settle (300ms) + reading-place save debounce (3s).
        await tester.pump(QuarkBookView.settleDelay * 2);
        await tester.pump(const Duration(seconds: 4));

        expect(saved, isNotEmpty);
        expect(saved.last.progress, 1.0);
        expect(finishButton, findsNothing);
        expect(backButton, findsOneWidget);
      },
    );

    testWidgets(
      'reaching the last page in paged mode saves progress 1.0 and hides Mark '
      'as finished',
      (tester) async {
        final saved =
            <({String locator, double progress, String? deviceName})>[];
        final result = await pumpReader(
          tester,
          state: ReadingState(
            locator: ReadingState.encodeBookLocator(
              const BookLocator(chapter: 1),
            ),
          ),
          settle: false,
          saved: saved,
        );

        result.controller.goToChapter(2);
        await tester.pump();
        await tester.pump();
        // Wait for reading-place save debounce (3s).
        await tester.pump(const Duration(seconds: 4));

        expect(saved, isNotEmpty);
        expect(saved.last.progress, 1.0);
        expect(finishButton, findsNothing);
        expect(backButton, findsOneWidget);
      },
    );

    testWidgets(
      'keeps QuarkBookNextUp and end panel composed without duplicate heading',
      (tester) async {
        const next = Book(
          path: 'books/treasure-island-2.epub',
          fileName: 'treasure-island-2.epub',
          title: 'Back to Treasure Island',
          series: 'Treasure',
          seriesIndex: 2,
        );
        await pumpReader(
          tester,
          state: ReadingState(
            locator: ReadingState.encodeBookLocator(
              const BookLocator(chapter: 2),
            ),
          ),
          settle: false,
          library: const [
            Book(
              path: 'books/treasure-island.epub',
              fileName: 'treasure-island.epub',
              series: 'Treasure',
              seriesIndex: 1,
            ),
            next,
          ],
        );

        await tester.scrollUntilVisible(
          backButton,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text("You've reached the end"), findsOneWidget);
        expect(find.text('The end'), findsNothing);
        expect(find.text('Next: Back to Treasure Island'), findsOneWidget);
        expect(finishButton, findsOneWidget);
        expect(backButton, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

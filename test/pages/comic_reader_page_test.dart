import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/comic_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/comic_manifest.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/comic_reader_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

// Valid 1x1 transparent PNG bytes so Image.memory decodes cleanly in tests.
final Uint8List _oneByOnePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

ComicManifest _manifest({bool rtl = false}) => ComicManifest(
  title: 'Galactic Heroes',
  rightToLeft: rtl,
  pages: [
    for (var i = 0; i < 4; i++)
      ComicPageInfo(
        index: i,
        name: 'page${i + 1}.png',
        mediaType: 'image/png',
        size: _oneByOnePng.length,
      ),
  ],
);

Future<void> _pumpPage(
  WidgetTester tester,
  ComicReaderController controller,
) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final router = GoRouter(
    initialLocation: '/read/comics/galactic.cbz',
    routes: [
      GoRoute(
        path: '/read/:path(.*)',
        builder: (_, state) => ComicReaderPage(
          filePath: state.pathParameters['path'] ?? '',
          controller: controller,
        ),
      ),
    ],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(
    MaterialApp.router(
      theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
      routerConfig: router,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'opens comic, switches layout mode and RTL, and saves/resumes page',
    (tester) async {
      String? storedLocator;
      double storedProgress = 0;

      ComicReaderController makeController() => ComicReaderController(
        path: 'comics/galactic.cbz',
        loadManifest: (_, {serial}) async => _manifest(rtl: false),
        loadPageBytes: (_, index, {serial, maxBytes = 0}) async => _oneByOnePng,
        loadReadingState: (_, {serial}) async => ReadingState(
          locator: storedLocator ?? '',
          progress: storedProgress,
        ),
        saveReadingState:
            (_, {serial, required locator, required progress}) async {
              storedLocator = locator;
              storedProgress = progress;
              return ReadingState(locator: locator, progress: progress);
            },
        saveDelay: Duration.zero,
      );

      final first = makeController();
      addTearDown(first.dispose);
      await _pumpPage(tester, first);

      expect(find.text('Galactic Heroes'), findsOneWidget);
      expect(find.byKey(const ValueKey('comic_page_0')), findsOneWidget);

      // Turn forward two pages via keyboard.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await first.flush();
      expect(first.currentPage, 2);
      expect(storedLocator, ReadingState.encodeComicPage(2));

      // Toggle right-to-left in the top bar.
      await tester.tap(find.byKey(const ValueKey('comic_rtl_toggle')));
      await tester.pumpAndSettle();
      expect(first.rightToLeft, isTrue);

      // Switch layout mode to Continuous via the layout menu.
      await tester.tap(find.byKey(const ValueKey('comic_layout_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('comic_layout_continuous')));
      await tester.pumpAndSettle();
      expect(first.layoutMode, ComicLayoutMode.continuous);
      expect(
        find.byKey(const ValueKey('comic_continuous_list')),
        findsOneWidget,
      );

      // Reopen with a fresh controller and verify page 2 is restored!
      final reopened = makeController();
      addTearDown(reopened.dispose);
      await _pumpPage(tester, reopened);
      expect(reopened.startPage, 2);
      expect(find.byKey(const ValueKey('comic_page_2')), findsOneWidget);
    },
  );

  testWidgets('renders BookReaderRefusal when comic is malformed', (
    tester,
  ) async {
    final controller = ComicReaderController(
      path: 'comics/bad.cbz',
      loadManifest: (_, {serial}) async =>
          throw const BookRefusal(BookRefusalCode.malformed),
      loadPageBytes: (_, index, {serial, maxBytes = 0}) async => _oneByOnePng,
      loadReadingState: (_, {serial}) async => const ReadingState(),
      saveReadingState:
          (_, {serial, required locator, required progress}) async =>
              ReadingState(locator: locator, progress: progress),
    );
    addTearDown(controller.dispose);

    await _pumpPage(tester, controller);
    expect(
      find.text(Errors.bookRefusal(BookRefusalCode.malformed)),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('book_refusal_download')), findsOneWidget);
  });

  testWidgets('renders locked BookReaderRefusal for password-locked CBR', (
    tester,
  ) async {
    final controller = ComicReaderController(
      path: 'comics/locked.cbr',
      loadManifest: (_, {serial}) async =>
          throw const BookRefusal(BookRefusalCode.protected),
      loadPageBytes: (_, index, {serial, maxBytes = 0}) async => _oneByOnePng,
      loadReadingState: (_, {serial}) async => const ReadingState(),
      saveReadingState:
          (_, {serial, required locator, required progress}) async =>
              ReadingState(locator: locator, progress: progress),
    );
    addTearDown(controller.dispose);

    await _pumpPage(tester, controller);
    expect(
      find.text(Errors.bookRefusal(BookRefusalCode.protected)),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('book_refusal_download')), findsOneWidget);
  });
}

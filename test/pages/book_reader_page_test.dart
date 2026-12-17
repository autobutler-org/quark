import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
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

/// The book reader page (#4842): each state it can be in, the bars that hide
/// for reading, the menu, and closing back to where the book was opened.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  const book = BookManifest(
    title: 'Treasure Island',
    chapterSizes: [100, 100, 100],
  );

  Future<GoRouter> pumpReader(
    WidgetTester tester, {
    Future<BookManifest> Function()? manifest,
    ReadingState state = const ReadingState(),
    String from = AppRoutes.books,
    Size size = const Size(1280, 800),
    bool settle = true,
  }) async {
    setViewport(tester, size);
    const path = 'books/treasure-island.epub';
    final controller = BookReaderController(
      path: path,
      loadManifest: (path, {serial}) => manifest?.call() ?? Future.value(book),
      loadChapter: (path, index, {serial}) async => _chapter(index),
      loadReadingState: (relPath, {serial}) async => state,
      saveReadingState:
          (relPath, {serial, required locator, required progress}) async =>
              const ReadingState(),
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
          path: '${AppRoutes.bookReader}/:path(.*)',
          builder: (_, state) => BookReaderPage(
            filePath: state.pathParameters['path'] ?? '',
            controller: controller,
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
    return router;
  }

  final menu = find.byKey(const ValueKey('book_reader_menu'));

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

    await tester.tapAt(tester.getCenter(view));
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    expect(find.text('Treasure Island'), findsNothing);

    await tester.tapAt(tester.getCenter(view));
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);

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
    final router = await pumpReader(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, AppRoutes.books);
    expect(find.text('books page'), findsOneWidget);
  });
}

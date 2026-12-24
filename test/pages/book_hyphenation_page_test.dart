import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/router.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// End-to-end widget tests for the Aa panel "Hyphenate words" switch inside
/// `BookReaderPage` (#4858).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  final fakeHyphenator = BookHyphenator(
    languageId: 'en-us',
    breakOffsets: (_) => const [],
  );

  Future<BookReaderController> pumpReader(
    WidgetTester tester, {
    required BookManifest manifest,
    ReaderSettings? initialSettings,
    bool supportsSoftHyphenRendering = true,
    List<String>? loadedTags,
  }) async {
    setViewport(tester, const Size(1280, 800));
    const path = 'books/moby-dick.epub';
    final controller = BookReaderController(
      path: path,
      onReachable: const Stream<void>.empty(),
      loadDeviceName: () async => 'Pixel 8',
      loadDeviceId: () async => 'dev-1',
      loadLocalPlace: (_, {serial}) async => null,
      saveLocalPlace: (_, _, {serial}) async {},
      deleteLocalPlace: (_, {serial}) async {},
      loadManifest: (_, {serial}) async => manifest,
      loadChapter: (_, _, {serial}) async => const [
        QuarkDocumentParagraph(
          runs: [
            QuarkDocumentRun(
              text:
                  'Call me Ishmael. Extraordinary internationalization '
                  'understanding.',
            ),
          ],
          characters: 67,
        ),
      ],
      loadReadingState: (_, {serial}) async => const ReadingState(),
      saveReadingState:
          (
            _, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => const ReadingState(),
      loadReaderSettings: () => initialSettings,
      saveReaderSettings: (_) async {},
      loadReaderTipsSeen: () => true,
      loadReaderStyles: () async => const [],
      saveReaderStyles: (styles) async => styles,
      listBooks: (_, _) async => const [],
      loadFont: (_, {regularOnly = false}) async {},
      supportsSoftHyphenRendering: supportsSoftHyphenRendering,
      loadHyphenator: (tag, {deviceCountryCode}) async {
        loadedTags?.add(tag);
        return fakeHyphenator;
      },
    );
    addTearDown(controller.dispose);

    final router = GoRouter(
      initialLocation: AppRoutes.bookReaderPath(path, from: AppRoutes.books),
      routes: [
        GoRoute(
          path: AppRoutes.books,
          builder: (_, _) => const Scaffold(body: Text('Books home')),
        ),
        GoRoute(
          path: '${AppRoutes.bookReader}/:path(.*)',
          builder: (_, state) => BookReaderPage(
            filePath: state.pathParameters['path'] ?? '',
            controller: controller,
            openExternal: (_) {},
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.light),
          Brightness.light,
        ),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  final aa = find.byKey(const ValueKey('reader_settings'));
  final alignJustify = find.byKey(const ValueKey('reader_align_justify'));
  final hyphenSwitch = find.byKey(const ValueKey('reader_hyphenate_switch'));

  testWidgets(
    'Aa panel activates Hyphenate words when Justified is chosen and toggles cleanly',
    (tester) async {
      final loaded = <String>[];
      final controller = await pumpReader(
        tester,
        manifest: const BookManifest(
          title: 'Moby-Dick',
          language: 'en-US',
          chapterSizes: [100],
        ),
        loadedTags: loaded,
      );

      await tester.tap(aa);
      await tester.pumpAndSettle();

      await tester.ensureVisible(hyphenSwitch);
      await tester.pumpAndSettle();

      // Default Left alignment shows inactive caption and loads no patterns.
      expect(find.text('Hyphenate words'), findsOneWidget);
      expect(find.text('Used when alignment is Justified'), findsOneWidget);
      expect(loaded, isEmpty);

      // Switching to Justified enables the plain-words switch and loads en-US.
      await tester.ensureVisible(alignJustify);
      await tester.pumpAndSettle();
      await tester.tap(alignJustify);
      await tester.pumpAndSettle();

      expect(
        find.text('Split long words at the end of a line'),
        findsOneWidget,
      );
      expect(loaded, ['en-US']);
      expect(controller.readerStyle.hyphenator, fakeHyphenator);

      // Tapping the switch turns hyphenation off without leaving Justified.
      await tester.ensureVisible(hyphenSwitch);
      await tester.pumpAndSettle();
      await tester.tap(hyphenSwitch);
      await tester.pumpAndSettle();

      expect(controller.readerSettings.textAlign, BookTextAlign.justify);
      expect(controller.readerSettings.hyphenate, isFalse);
      expect(controller.readerStyle.hyphenator, isNull);
    },
  );

  testWidgets('shows honest caption for unsupported book language', (
    tester,
  ) async {
    await pumpReader(
      tester,
      manifest: const BookManifest(
        title: 'Untitled',
        language: '',
        chapterSizes: [100],
      ),
      initialSettings: const ReaderSettings(textAlign: BookTextAlign.justify),
    );

    await tester.tap(aa);
    await tester.pumpAndSettle();
    await tester.ensureVisible(hyphenSwitch);
    await tester.pumpAndSettle();

    expect(find.text("Not available for this book's language"), findsOneWidget);
  });

  testWidgets(
    'shows honest browser caption when web soft hyphens unsupported',
    (tester) async {
      await pumpReader(
        tester,
        manifest: const BookManifest(
          title: 'Moby-Dick',
          language: 'en-US',
          chapterSizes: [100],
        ),
        initialSettings: const ReaderSettings(textAlign: BookTextAlign.justify),
        supportsSoftHyphenRendering: false,
      );

      await tester.tap(aa);
      await tester.pumpAndSettle();
      await tester.ensureVisible(hyphenSwitch);
      await tester.pumpAndSettle();

      expect(find.text('Not available in the browser yet'), findsOneWidget);
    },
  );
}

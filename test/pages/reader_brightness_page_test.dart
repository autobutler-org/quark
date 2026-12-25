import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/reader_brightness_service.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// End-to-end widget tests for reader warmth inside `BookReaderPage` (#4861):
/// Aa panel controls, GPU ColorFilter application and bypass, Dark/Sepia theme
/// composition, full-color picture viewer outside the filter, restoration on
/// leaving the reader, reduced motion instant updates, and Reset to defaults.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  const book = BookManifest(title: 'Treasure Island', chapterSizes: [100]);

  Future<({BookReaderController controller, GoRouter router})> pumpReader(
    WidgetTester tester, {
    ReaderSettings? initialSettings,
    List<ReaderSettings?>? savedSettings,
    ReaderBrightnessService? brightnessService,
    bool disableAnimations = false,
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    const path = 'books/treasure-island.epub';
    final controller = BookReaderController(
      path: path,
      onReachable: const Stream<void>.empty(),
      loadDeviceName: () async => 'Pixel 8',
      loadDeviceId: () async => 'dev-1',
      loadLocalPlace: (_, {serial}) async => null,
      saveLocalPlace: (_, _, {serial}) async {},
      deleteLocalPlace: (_, {serial}) async {},
      loadManifest: (_, {serial}) async => book,
      loadChapter: (_, _, {serial}) async => const [
        QuarkDocumentParagraph(
          runs: [
            QuarkDocumentRun(text: 'The doctor asked me to write the story.'),
          ],
          characters: 39,
        ),
        QuarkDocumentImage(part: 'images/map.png', alt: 'Map of the island'),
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
      saveReaderSettings: (settings) async => savedSettings?.add(settings),
      loadReaderTipsSeen: () => true,
      loadReaderStyles: () async => const [],
      saveReaderStyles: (styles) async => styles,
      listBooks: (_, _) async => const [],
      loadFont: (_, {regularOnly = false}) async {},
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
            brightnessService: brightnessService,
            openExternal: (_) {},
            imageBuilder: (_, image) => Container(
              key: const ValueKey('test_picture_body'),
              width: 120,
              height: 80,
              color: const Color(0xFF336699),
            ),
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
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: disableAnimations),
          child: child!,
        ),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return (controller: controller, router: router);
  }

  final aa = find.byKey(const ValueKey('reader_settings'));
  final warmthUp = find.byKey(const ValueKey('reader_warmth_up'));
  final warmthDown = find.byKey(const ValueKey('reader_warmth_down'));
  final warmthFilter = find.byKey(const ValueKey('reader_warmth_filter'));

  testWidgets(
    'Aa panel shows Warmth at the top without scrolling on a phone, applies '
    'filter immediately, and removes it when leaving the reader',
    (tester) async {
      final saved = <ReaderSettings?>[];
      final (:controller, :router) = await pumpReader(
        tester,
        savedSettings: saved,
        size: const Size(360, 640),
      );

      // Off by default: no ColorFiltered overhead.
      expect(warmthFilter, findsNothing);

      await tester.tap(aa);
      await tester.pumpAndSettle();

      // Visible right away on a phone without scrolling.
      expect(find.byType(QuarkReaderLightControl), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);

      await tester.tap(warmthUp);
      await tester.pump();
      expect(controller.readerSettings.warmth, 0.1);
      expect(find.text('1 of 10'), findsOneWidget);
      expect(warmthFilter, findsOneWidget);
      expect(
        tester.widget<ColorFiltered>(warmthFilter).colorFilter,
        ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.1)),
      );
      expect(saved.last?.warmth, 0.1);

      await tester.tap(warmthDown);
      await tester.pump();
      expect(controller.readerSettings.warmth, 0.0);
      expect(warmthFilter, findsNothing);

      // Turn warmth back on and leave the reader: rest of app has no filter.
      await tester.tap(warmthUp);
      await tester.pump();
      expect(warmthFilter, findsOneWidget);

      router.go(AppRoutes.books);
      await tester.pumpAndSettle();
      expect(find.text('Books home'), findsOneWidget);
      expect(warmthFilter, findsNothing);
    },
  );

  testWidgets(
    'composes cleanly with Dark and Sepia themes and honors reduced motion',
    (tester) async {
      final (:controller, router: _) = await pumpReader(
        tester,
        initialSettings: const ReaderSettings(pageColor: 'dark', warmth: 0.5),
        disableAnimations: true,
      );

      expect(warmthFilter, findsOneWidget);
      expect(
        tester.widget<ColorFiltered>(warmthFilter).colorFilter,
        ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.5)),
      );

      // Switching to Sepia keeps warmth active without silently disabling it.
      controller.setPageColor('sepia');
      await tester.pump();
      expect(controller.readerSettings.pageColor, 'sepia');
      expect(controller.readerSettings.warmth, 0.5);
      expect(warmthFilter, findsOneWidget);

      // Under reduced motion, stepping warmth updates in a single frame.
      controller.setWarmthStep(8);
      await tester.pump();
      expect(
        tester.widget<ColorFiltered>(warmthFilter).colorFilter,
        ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.8)),
      );
    },
  );

  testWidgets('full-screen picture viewer stays outside the warmth filter', (
    tester,
  ) async {
    await pumpReader(
      tester,
      initialSettings: const ReaderSettings(warmth: 0.7),
    );
    expect(warmthFilter, findsOneWidget);

    // Tap the inline picture to open QuarkBookPictureViewer.
    await tester.tap(find.byKey(const ValueKey('test_picture_body')));
    await tester.pumpAndSettle();

    final viewer = find.byType(QuarkBookPictureViewer);
    expect(viewer, findsOneWidget);
    // No QuarkReaderWarmthFilter ancestor wraps the pushed picture viewer.
    expect(
      find.ancestor(of: viewer, matching: find.byType(QuarkReaderWarmthFilter)),
      findsNothing,
    );
  });

  testWidgets('Reset to defaults resets warmth and names it in the dialog', (
    tester,
  ) async {
    final saved = <ReaderSettings?>[];
    final (:controller, router: _) = await pumpReader(
      tester,
      initialSettings: const ReaderSettings(warmth: 0.6),
      savedSettings: saved,
    );
    expect(warmthFilter, findsOneWidget);

    await tester.tap(aa);
    await tester.pumpAndSettle();

    final resetButton = find.byKey(const ValueKey('reader_reset'));
    await tester.ensureVisible(resetButton);
    await tester.tap(resetButton);
    await tester.pumpAndSettle();

    expect(find.textContaining('Warmth'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('reader_reset_confirm')));
    await tester.pumpAndSettle();

    expect(controller.readerSettings.warmth, 0.0);
    expect(warmthFilter, findsNothing);
    expect(saved.last, isNull);
  });

  testWidgets('BookReaderPage shows Brightness row when supported, restores on '
      'background and close, and resets brightness on Reset to defaults', (
    tester,
  ) async {
    final hardwareCalls = <String>[];
    final brightness = ReaderBrightnessService(
      isSupported: true,
      getSystemBrightness: () async => 0.55,
      setHardwareBrightness: (v) async =>
          hardwareCalls.add('set:${v.toStringAsFixed(2)}'),
      suspendHardwareBrightness: () async => hardwareCalls.add('suspend'),
      resetHardwareBrightness: () async => hardwareCalls.add('reset'),
    );
    addTearDown(brightness.dispose);

    final (:router, controller: _) = await pumpReader(
      tester,
      brightnessService: brightness,
    );

    await tester.tap(aa);
    await tester.pumpAndSettle();

    expect(find.text('Brightness'), findsOneWidget);
    expect(find.text('Device'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader_brightness_down')));
    await tester.pump();
    expect(find.text('45%'), findsOneWidget);
    expect(hardwareCalls.last, 'set:0.45');

    // Lifecycle pause suspends and resume re-applies.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(hardwareCalls.last, 'suspend');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(hardwareCalls.last, 'set:0.45');

    // Reset to defaults names brightness and restores Match device.
    final resetButton = find.byKey(const ValueKey('reader_reset'));
    await tester.ensureVisible(resetButton);
    await tester.tap(resetButton);
    await tester.pumpAndSettle();
    expect(find.textContaining('Warmth, brightness'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader_reset_confirm')));
    await tester.pumpAndSettle();
    expect(brightness.isMatchingDevice, isTrue);
    expect(hardwareCalls.last, 'reset');

    // Override again and navigate away: restores system brightness.
    final brightnessUp = find.byKey(const ValueKey('reader_brightness_up'));
    await tester.ensureVisible(brightnessUp);
    await tester.pumpAndSettle();
    await tester.tap(brightnessUp);
    await tester.pump();
    expect(hardwareCalls.last, 'set:0.65');

    router.go(AppRoutes.books);
    await tester.pumpAndSettle();
    expect(hardwareCalls.last, 'reset');
  });
}

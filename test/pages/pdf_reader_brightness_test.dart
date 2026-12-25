import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/pages/pdf_viewer_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/reader_brightness_service.dart';
import 'package:quark/utils/pdf_page_color_filter.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// End-to-end widget tests for sharing Warmth and Brightness controls between
/// `BookReaderPage` (EPUB) and `PdfViewerPage` (PDF) (#5482):
/// - `QuarkReaderWarmthFilter` wrapping `PdfViewerPage` and `PdfViewerPage.bytes`
/// - `QuarkReaderLightControl` inside the PDF **View** panel
/// - Shared `SharedPreferences` / `AppSettings.readerSettings` warmth across
///   EPUB and PDF
/// - Hardware brightness visibility when supported vs. hidden when unsupported
/// - Brightness updates, **Match device**, **Reset to defaults**, disposal
///   restore, and background `AppLifecycleState` restoration.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
  });

  PdfReaderController makePdfController({
    Map<Orientation, PdfViewSettings>? views,
  }) {
    final store = views ?? <Orientation, PdfViewSettings>{};
    return PdfReaderController(
      path: 'papers/manual.pdf',
      listAnnotations: (_, {serial}) async => const [],
      loadViewSettings: (orientation) =>
          store[orientation] ?? const PdfViewSettings(),
      saveViewSettings: (orientation, settings) async {
        store[orientation] = settings;
      },
      loadReadingState: (_, {serial}) async => const ReadingState(),
      saveReadingState:
          (
            _, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => const ReadingState(),
      loadDeviceName: () async => 'Pixel 8',
    );
  }

  BookReaderController makeEpubController() => BookReaderController(
    path: 'books/treasure-island.epub',
    onReachable: const Stream<void>.empty(),
    loadDeviceName: () async => 'Pixel 8',
    loadDeviceId: () async => 'dev-1',
    loadLocalPlace: (_, {serial}) async => null,
    saveLocalPlace: (_, _, {serial}) async {},
    deleteLocalPlace: (_, {serial}) async {},
    loadManifest: (_, {serial}) async =>
        const BookManifest(title: 'Treasure Island', chapterSizes: [100]),
    loadChapter: (_, _, {serial}) async => const [
      QuarkDocumentParagraph(
        runs: [
          QuarkDocumentRun(text: 'The doctor asked me to write the story.'),
        ],
        characters: 39,
      ),
    ],
    loadReadingState: (_, {serial}) async => const ReadingState(),
    saveReadingState:
        (_, {serial, required locator, required progress, deviceName}) async =>
            const ReadingState(),
    loadReaderTipsSeen: () => true,
    loadReaderStyles: () async => const [],
    saveReaderStyles: (styles) async => styles,
    listBooks: (_, _) async => const [],
    loadFont: (_, {regularOnly = false}) async {},
  );

  final aa = find.byKey(const ValueKey('reader_settings'));
  final warmthUp = find.byKey(const ValueKey('reader_warmth_up'));
  final warmthDown = find.byKey(const ValueKey('reader_warmth_down'));
  final warmthFilter = find.byKey(const ValueKey('reader_warmth_filter'));
  final brightnessUp = find.byKey(const ValueKey('reader_brightness_up'));
  final brightnessDown = find.byKey(const ValueKey('reader_brightness_down'));
  final brightnessAuto = find.byKey(const ValueKey('reader_brightness_auto'));

  testWidgets(
    'PDF View panel shows Warmth at the top, updates QuarkReaderWarmthFilter '
    'live across page colors, and hides Brightness when unsupported',
    (tester) async {
      setViewport(tester, const Size(360, 640));
      final unsupportedBrightness = ReaderBrightnessService(isSupported: false);
      addTearDown(unsupportedBrightness.dispose);
      final pdfController = makePdfController();
      addTearDown(pdfController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewerPage(
            filePath: 'papers/manual.pdf',
            name: 'manual.pdf',
            controller: pdfController,
            brightnessService: unsupportedBrightness,
            loadTipsSeen: () => true,
          ),
        ),
      );
      await tester.pump();

      // Off at 0.0: bypassed without inserting a ColorFiltered layer.
      expect(warmthFilter, findsNothing);

      await tester.tap(aa);
      await tester.pump();

      expect(find.byType(QuarkReaderLightControl), findsOneWidget);
      expect(find.text('Warmth'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);
      // Unsupported platform (Web / Linux): Brightness row stays hidden.
      expect(find.text('Brightness'), findsNothing);
      expect(brightnessUp, findsNothing);
      expect(brightnessDown, findsNothing);

      // Step Warmth up and verify the multiplicative matrix wraps the PDF view.
      await tester.tap(warmthUp);
      await tester.pump();
      await tester.tap(warmthUp);
      await tester.pump();

      expect(pdfController.warmth, 0.2);
      expect(find.text('2 of 10'), findsOneWidget);
      expect(warmthFilter, findsOneWidget);
      expect(
        tester.widget<ColorFiltered>(warmthFilter).colorFilter,
        ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.2)),
      );
      expect(
        find.descendant(of: warmthFilter, matching: find.byType(PdfViewer)),
        findsOneWidget,
      );

      // Composes cleanly with PDF Dark mode without disabling either filter.
      final darkChip = find.byKey(const ValueKey('reader_pdf_color_dark'));
      await tester.ensureVisible(darkChip);
      await tester.pump();
      await tester.tap(darkChip);
      await tester.pump();

      expect(
        tester
            .widget<PdfViewer>(find.byType(PdfViewer))
            .params
            .pageImageColorFilter,
        pdfPageColorFilter(PdfPageColor.dark),
      );
      expect(warmthFilter, findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('PdfViewerPage.bytes also honors persisted reader warmth', (
    tester,
  ) async {
    await AppSettings.instance.setReaderSettings(
      const ReaderSettings(warmth: 0.4),
    );
    final bytes = Uint8List.fromList('%PDF-1.4'.codeUnits);

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewerPage.bytes(bytes: bytes, name: 'version.pdf'),
      ),
    );
    await tester.pump();

    expect(warmthFilter, findsOneWidget);
    expect(
      tester.widget<ColorFiltered>(warmthFilter).colorFilter,
      ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.4)),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'switching between EPUB and PDF shares persisted Warmth and session '
    'Brightness while restoring hardware brightness whenever closed',
    (tester) async {
      setViewport(tester, const Size(1280, 800));
      final hardwareCalls = <String>[];
      final sharedBrightness = ReaderBrightnessService(
        isSupported: true,
        getSystemBrightness: () async => 0.55,
        setHardwareBrightness: (v) async =>
            hardwareCalls.add('set:${v.toStringAsFixed(2)}'),
        suspendHardwareBrightness: () async => hardwareCalls.add('suspend'),
        resetHardwareBrightness: () async => hardwareCalls.add('reset'),
      );
      addTearDown(sharedBrightness.dispose);

      // 1. Open an EPUB, set font + Warmth (step 3 -> 0.3) + Brightness (step 7 -> 75%).
      final firstEpub = makeEpubController();
      late final BookReaderController secondEpub;
      final pdfController = makePdfController();
      addTearDown(pdfController.dispose);

      final router = GoRouter(
        initialLocation: '/epub-1',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('Library')),
          ),
          GoRoute(
            path: '/epub-1',
            builder: (_, _) => BookReaderPage(
              key: const ValueKey('epub_1'),
              filePath: 'books/treasure-island.epub',
              controller: firstEpub,
              brightnessService: sharedBrightness,
              openExternal: (_) {},
            ),
          ),
          GoRoute(
            path: '/pdf',
            builder: (_, _) => PdfViewerPage(
              filePath: 'papers/manual.pdf',
              name: 'manual.pdf',
              controller: pdfController,
              brightnessService: sharedBrightness,
              loadTipsSeen: () => true,
            ),
          ),
          GoRoute(
            path: '/epub-2',
            builder: (_, _) => BookReaderPage(
              key: const ValueKey('epub_2'),
              filePath: 'books/treasure-island.epub',
              controller: secondEpub,
              brightnessService: sharedBrightness,
              openExternal: (_) {},
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      firstEpub.setFont(BookFont.literata);
      await tester.tap(aa);
      await tester.pumpAndSettle();

      for (var i = 0; i < 3; i++) {
        await tester.tap(warmthUp);
        await tester.pump();
      }
      await tester.tap(brightnessUp); // 5 -> 6 (65%)
      await tester.pump();
      await tester.tap(brightnessUp); // 6 -> 7 (75%)
      await tester.pump();

      expect(AppSettings.instance.readerSettings?.warmth, 0.3);
      expect(sharedBrightness.overrideBrightness, 0.75);
      expect(find.text('75%'), findsOneWidget);
      expect(hardwareCalls.last, 'set:0.75');

      // 2. Close the EPUB: hardware brightness restores immediately.
      router.go('/home');
      await tester.pumpAndSettle();
      firstEpub.dispose();
      expect(hardwareCalls.last, 'reset');

      // 3. Open a PDF: inherits 0.3 Warmth from SharedPreferences and re-applies
      // 75% session Brightness automatically!
      router.go('/pdf');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(pdfController.warmth, 0.3);
      expect(warmthFilter, findsOneWidget);
      expect(
        tester.widget<ColorFiltered>(warmthFilter).colorFilter,
        ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.3)),
      );
      expect(hardwareCalls.last, 'set:0.75');

      // Adjust Warmth (3 -> 2) and Brightness (7 -> 6, 65%) inside the PDF.
      await tester.tap(aa);
      await tester.pump();
      expect(find.text('3 of 10'), findsOneWidget);
      expect(find.text('75%'), findsOneWidget);

      await tester.tap(warmthDown);
      await tester.pump();
      await tester.tap(brightnessDown);
      await tester.pump();

      expect(AppSettings.instance.readerSettings?.warmth, 0.2);
      expect(AppSettings.instance.readerSettings?.font, BookFont.literata);
      expect(sharedBrightness.overrideBrightness, 0.65);
      expect(hardwareCalls.last, 'set:0.65');

      // 4. Close the PDF and open a second EPUB: picks up 0.2 Warmth and 65%
      // Brightness, and still has Literata font!
      router.go('/home');
      await tester.pumpAndSettle();
      expect(hardwareCalls.last, 'reset');

      secondEpub = makeEpubController();
      router.go('/epub-2');
      await tester.pumpAndSettle();

      expect(secondEpub.readerSettings.warmth, 0.2);
      expect(secondEpub.readerSettings.font, BookFont.literata);
      expect(hardwareCalls.last, 'set:0.65');

      await tester.pumpWidget(const SizedBox());
      secondEpub.dispose();
      expect(hardwareCalls.last, 'reset');
    },
  );

  testWidgets(
    'PdfViewerPage restores hardware brightness on background lifecycle, '
    'Match device, Reset to defaults, and disposal',
    (tester) async {
      setViewport(tester, const Size(1280, 800));
      final hardwareCalls = <String>[];
      final externalChanges = StreamController<double>.broadcast();
      addTearDown(externalChanges.close);

      final brightness = ReaderBrightnessService(
        isSupported: true,
        getSystemBrightness: () async => 0.55,
        setHardwareBrightness: (v) async =>
            hardwareCalls.add('set:${v.toStringAsFixed(2)}'),
        suspendHardwareBrightness: () async => hardwareCalls.add('suspend'),
        resetHardwareBrightness: () async => hardwareCalls.add('reset'),
        externalBrightnessChanges: externalChanges.stream,
      );
      addTearDown(brightness.dispose);

      await AppSettings.instance.setReaderSettings(
        const ReaderSettings(font: BookFont.literata, warmth: 0.5),
      );

      final pdfController = makePdfController();
      addTearDown(pdfController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewerPage(
            filePath: 'papers/manual.pdf',
            name: 'manual.pdf',
            controller: pdfController,
            brightnessService: brightness,
            loadTipsSeen: () => true,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(aa);
      await tester.pump();

      // Initially matching device: shows "Device" and hides Match device button.
      expect(find.text('Brightness'), findsOneWidget);
      expect(find.text('Device'), findsOneWidget);
      expect(brightnessAuto, findsNothing);

      // Step brightness down twice: 55% -> 45% -> 35%.
      await tester.tap(brightnessDown);
      await tester.pump();
      await tester.tap(brightnessDown);
      await tester.pump();
      expect(find.text('35%'), findsOneWidget);
      expect(brightnessAuto, findsOneWidget);
      expect(hardwareCalls.last, 'set:0.35');

      // Moving PdfViewerPage to the background suspends and restores system
      // brightness; resuming re-applies 35%.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(hardwareCalls.last, 'suspend');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(hardwareCalls.last, 'set:0.35');

      // Tapping Match device restores system brightness and hides the button.
      await tester.tap(brightnessAuto);
      await tester.pump();
      expect(brightness.isMatchingDevice, isTrue);
      expect(find.text('Device'), findsOneWidget);
      expect(brightnessAuto, findsNothing);
      expect(hardwareCalls.last, 'reset');

      // Override brightness again, then tap Reset to defaults in the View panel:
      // resets PDF view, resets Warmth to Off (preserving EPUB font), and
      // restores system brightness.
      await tester.tap(brightnessDown);
      await tester.pump();
      expect(brightness.isMatchingDevice, isFalse);
      expect(warmthFilter, findsOneWidget);

      final resetButton = find.byKey(const ValueKey('reader_reset'));
      await tester.ensureVisible(resetButton);
      await tester.pump();
      await tester.tap(resetButton);
      await tester.pump();

      expect(pdfController.warmth, 0.0);
      expect(warmthFilter, findsNothing);
      expect(brightness.isMatchingDevice, isTrue);
      expect(hardwareCalls.last, 'reset');
      expect(AppSettings.instance.readerSettings?.warmth, 0.0);
      expect(AppSettings.instance.readerSettings?.font, BookFont.literata);

      // Override once more and dispose PdfViewerPage: restores cleanly.
      await tester.ensureVisible(brightnessUp);
      await tester.pump();
      await tester.tap(brightnessUp);
      await tester.pump();
      expect(hardwareCalls.last, 'set:0.65');

      await tester.pumpWidget(const SizedBox());
      expect(hardwareCalls.last, 'reset');
    },
  );
}

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_text_locator.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/pdf_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark/utils/pdf_page_color_filter.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/widgets/book_reader/book_resume_notice.dart';
import 'package:quark/widgets/pdf_viewer/pdf_view_layout.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_file_picker_platform.dart';
import '../support/pdf_fixtures.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// Minimal page double for resolving [PdfViewerParams.layoutStrategy] without
/// native PDFium in headless widget tests.
class _FakePdfPage implements PdfPage {
  _FakePdfPage(this.pageNumber);

  @override
  final int pageNumber;

  @override
  double get width => 612;

  @override
  double get height => 792;

  @override
  PdfPageRotation get rotation => PdfPageRotation.none;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// pdfrx draws the pages on every platform (#4902). These run off web, so
// "Open in the browser's viewer" is never offered here.
void main() {
  /// The view kept on this device for each orientation, and every view kept.
  late Map<Orientation, PdfViewSettings> views;
  late List<(Orientation, PdfViewSettings)> kept;

  setUp(() {
    views = {};
    kept = [];
  });

  /// A reader whose services are fakes: a saved place on page 3 of a PDF
  /// last read on [savedOn], seen from a device called "This phone", with
  /// its view kept in [views].
  PdfReaderController reader({
    String path = 'papers/report.pdf',
    String? serial,
    String savedOn = 'This phone',
    PdfMarginTrim? cachedTrim,
    void Function(String key, PdfMarginTrim trim)? onSaveTrim,
  }) => PdfReaderController(
    listAnnotations: (_, {serial}) async => const [],
    path: path,
    serial: serial,
    loadViewSettings: (orientation) =>
        views[orientation] ?? const PdfViewSettings(),
    saveViewSettings: (orientation, settings) async {
      views[orientation] = settings;
      kept.add((orientation, settings));
    },
    loadMarginTrim: (_) => cachedTrim,
    saveMarginTrim: (key, trim) async => onSaveTrim?.call(key, trim),
    loadReadingState: (relPath, {serial}) async => ReadingState(
      locator: '{"page":3,"y":0.25}',
      progress: 0.3,
      deviceName: savedOn,
    ),
    saveReadingState:
        (
          relPath, {
          serial,
          required locator,
          required progress,
          deviceName,
        }) async => const ReadingState(),
    loadDeviceName: () async => 'This phone',
  );

  Future<void> pumpPage(WidgetTester tester, PdfViewerPage page) async {
    await tester.pumpWidget(MaterialApp(home: page));
    // The saved place is read before the pages are shown.
    await tester.pump();
  }

  Future<void> pumpViewer(
    WidgetTester tester, {
    String? serial,
    bool tipsSeen = true,
  }) => pumpPage(
    tester,
    PdfViewerPage(
      filePath: 'papers/report.pdf',
      name: 'report.pdf',
      serial: serial,
      controller: reader(serial: serial),
      loadTipsSeen: () => tipsSeen,
    ),
  );

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('book_reader_menu')));
    await tester.pump();
  }

  testWidgets('offers Download and Open with in the More menu', (tester) async {
    await pumpViewer(tester);

    expect(find.text('report.pdf'), findsOneWidget);
    await openMenu(tester);
    expect(find.byKey(const ValueKey('book_reader_download')), findsOneWidget);
    // Tests are not web, so the system hand-off is offered, and the
    // browser's viewer is not.
    expect(find.byKey(const ValueKey('book_reader_open_with')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_reader_open_in_browser')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a loader shows until the saved place is read', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewerPage(
          filePath: 'papers/report.pdf',
          name: 'report.pdf',
          controller: reader(),
          loadTipsSeen: () => true,
        ),
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byType(PdfViewer), findsNothing);
    await tester.pump();
    expect(find.byType(PdfViewer), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tapping the middle hides the bar, and again brings it back', (
    tester,
  ) async {
    await pumpViewer(tester);
    final middle = tester.getCenter(find.byType(QuarkBookTapRegion));

    await tester.tapAt(middle);
    await tester.pump();
    expect(find.byKey(const ValueKey('book_reader_menu')), findsNothing);

    await tester.tapAt(middle);
    await tester.pump();
    expect(find.byKey(const ValueKey('book_reader_menu')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('says when it picked up where another device left off', (
    tester,
  ) async {
    await pumpPage(
      tester,
      PdfViewerPage(
        filePath: 'papers/report.pdf',
        name: 'report.pdf',
        controller: reader(savedOn: 'Living room computer'),
        loadTipsSeen: () => true,
      ),
    );

    expect(
      find.text('Picked up where you left off on Living room computer'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('book_resume_dismiss')));
    await tester.pump();
    expect(find.byType(BookResumeNotice), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('says nothing when this device left off there', (tester) async {
    await pumpViewer(tester);
    expect(find.byType(BookResumeNotice), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reads the file by URL, in ranges, without a token in it', (
    tester,
  ) async {
    await pumpViewer(tester);

    final ref =
        tester.widget<PdfViewer>(find.byType(PdfViewer)).documentRef
            as PdfDocumentRefUri;
    expect(ref.uri.path, '$apiBasePath/files/download');
    expect(ref.uri.queryParameters, {'filePath': 'papers/report.pdf'});
    expect(ref.preferRangeAccess, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a PDF that cannot be loaded says so in plain words', (
    tester,
  ) async {
    await pumpViewer(tester);
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
    final context = tester.element(find.byType(PdfViewer));

    // pdfrx calls this with whatever the load threw.
    final banner = viewer.params.errorBannerBuilder!(
      context,
      Exception('SocketException: errno = 61, http://quark.local/secret'),
      null,
      viewer.documentRef,
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: banner)));

    expect(find.byType(EmptyStateWidget), findsOneWidget);
    expect(find.textContaining("Couldn't open the file"), findsOneWidget);
    expect(find.textContaining('errno'), findsNothing);
  });

  testWidgets('asks the right device for the file', (tester) async {
    await pumpViewer(tester, serial: 'disk-2');

    final ref =
        tester.widget<PdfViewer>(find.byType(PdfViewer)).documentRef
            as PdfDocumentRefUri;
    expect(ref.uri.queryParameters, {
      'filePath': 'papers/report.pdf',
      'serial': 'disk-2',
    });
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('shows the loader while the PDF loads', (tester) async {
    await pumpViewer(tester);
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
    final context = tester.element(find.byType(PdfViewer));

    final banner = viewer.params.loadingBannerBuilder!(context, 0, null);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: banner)));

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the back button calls onClose', (tester) async {
    var closed = 0;
    await pumpPage(
      tester,
      PdfViewerPage(
        filePath: 'papers/report.pdf',
        name: 'report.pdf',
        onClose: () => closed++,
        controller: reader(),
        loadTipsSeen: () => true,
      ),
    );

    await tester.tap(find.byType(BackButton));
    expect(closed, 1);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (label, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('a long name fits the top bar on a $label screen', (
      tester,
    ) async {
      setViewport(tester, size);
      await pumpPage(
        tester,
        PdfViewerPage(
          filePath: 'papers/report.pdf',
          name: '${'quarterly report ' * 6}.pdf',
          onClose: () {},
          controller: reader(savedOn: 'Living room computer'),
          loadTipsSeen: () => true,
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('book_reader_menu')), findsOneWidget);
      expect(find.byType(BookResumeNotice), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  group('when the PDF is gone from the Quark', () {
    late Directory saveDir;
    setUp(() {
      // A desktop download asks where to save before it downloads (#3150).
      saveDir = Directory.systemTemp.createTempSync('pdf_viewer_save');
      FilePickerPlatform.instance = FakeFilePickerPlatform(saveDir);
      sharedHttpClientFactory = () =>
          MockClient((_) async => http.Response('', 404));
      resetSharedHttpClient();
    });
    tearDown(() {
      sharedHttpClientFactory = buildLocalTrustHttpClient;
      resetSharedHttpClient();
      saveDir.deleteSync(recursive: true);
    });

    for (final (key, sentence) in [
      ('book_reader_download', "Couldn't download the file — it's no"),
      ('book_reader_open_with', "Couldn't open the file — it's no"),
    ]) {
      testWidgets('$key says so in plain words', (tester) async {
        await pumpViewer(tester);

        await openMenu(tester);
        await tester.tap(find.byKey(ValueKey(key)));
        // The fake client and save dialog answer in microtasks; no real I/O
        // to wait on.
        await tester.pump();
        await tester.pump();

        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.textContaining(sentence), findsOneWidget);
        expect(find.textContaining('404'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  // #4903: one page, two pages or scrolling, fitted whole or to the width.
  group('View panel', () {
    PdfViewerParams params(WidgetTester tester) =>
        tester.widget<PdfViewer>(find.byType(PdfViewer)).params;

    /// Taps the panel's control under [key], scrolled into view: on a
    /// phone the panel takes half the height and scrolls.
    Future<void> tapPanel(WidgetTester tester, String key) async {
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
    }

    Future<void> openView(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('reader_settings')));
      await tester.pump();
    }

    testWidgets('opens from the Aa button with the View section', (
      tester,
    ) async {
      await pumpViewer(tester);
      expect(find.byType(QuarkReaderPdfViewControl), findsNothing);

      await openView(tester);
      expect(find.byType(QuarkReaderPdfViewControl), findsOneWidget);
      // Only what applies to a PDF: no text size or font.
      expect(find.byType(QuarkReaderTextSizeControl), findsNothing);
      expect(find.byType(QuarkReaderFontControl), findsNothing);
      // The panel takes the scrubber's place.
      expect(find.byType(QuarkBookScrubber), findsNothing);

      await tester.tap(find.byKey(const ValueKey('reader_settings_close')));
      await tester.pump();
      expect(find.byType(QuarkReaderPdfViewControl), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('scrolls a page-wide column until something is picked', (
      tester,
    ) async {
      await pumpViewer(tester);
      expect(params(tester).paging, isNull);
      expect(
        params(tester).layoutStrategy,
        const SequentialPagesLayout(fitMode: PdfFitMode.fill),
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('each mode lays the pages out with pdfrx, and is kept', (
      tester,
    ) async {
      setViewport(tester, const Size(360, 640));
      await pumpViewer(tester);
      await openView(tester);

      await tapPanel(tester, 'reader_pdf_fit_wholePage');
      await tapPanel(tester, 'reader_pdf_mode_onePage');
      await tester.pump();
      expect(params(tester).paging, isNotNull);
      expect(
        params(tester).layoutStrategy,
        const SequentialPagesLayout(
          scrollDirection: Axis.horizontal,
          fitMode: PdfFitMode.fit,
        ),
      );

      await tapPanel(tester, 'reader_pdf_mode_twoPages');
      await tester.pump();
      expect(params(tester).paging, isNotNull);
      expect(
        (params(tester).layoutStrategy as PdfTwoPagesLayout).coverAlone,
        isTrue,
      );

      await tapPanel(tester, 'reader_pdf_cover_alone');
      await tester.pump();
      expect(
        (params(tester).layoutStrategy as PdfTwoPagesLayout).coverAlone,
        isFalse,
      );

      await tapPanel(tester, 'reader_pdf_mode_scrolling');
      await tester.pump();
      expect(params(tester).paging, isNull);

      expect(kept.map((each) => each.$1).toSet(), {Orientation.portrait});
      expect(
        views[Orientation.portrait],
        const PdfViewSettings(fit: PdfPageFit.wholePage, coverAlone: false),
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('upright and sideways each keep their own view', (
      tester,
    ) async {
      views[Orientation.landscape] = const PdfViewSettings(
        mode: PdfViewMode.twoPages,
      );
      setViewport(tester, const Size(1280, 800));
      await pumpViewer(tester);
      expect(params(tester).layoutStrategy, isA<PdfTwoPagesLayout>());

      setViewport(tester, const Size(800, 1280));
      await tester.pump();
      expect(params(tester).paging, isNull);
      expect(params(tester).layoutStrategy, isNot(isA<PdfTwoPagesLayout>()));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the keys turn pages only while pages turn', (tester) async {
      await pumpViewer(tester);
      final context = tester.element(find.byType(PdfViewer));
      bool? press(LogicalKeyboardKey key) =>
          params(tester).onKey!(const PdfViewerKeyHandlerParams(), key, true);

      // Scrolling leaves every key to pdfrx.
      expect(press(LogicalKeyboardKey.arrowRight), isNull);

      await openView(tester);
      await tapPanel(tester, 'reader_pdf_mode_onePage');
      await tester.pump();
      for (final key in [
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.pageDown,
        LogicalKeyboardKey.pageUp,
        LogicalKeyboardKey.space,
      ]) {
        expect(press(key), isTrue, reason: '$key');
      }
      expect(press(LogicalKeyboardKey.home), isNull);
      expect(context.mounted, isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('reset puts the view back to a page-wide column', (
      tester,
    ) async {
      views[Orientation.portrait] = const PdfViewSettings(
        mode: PdfViewMode.onePage,
        fit: PdfPageFit.wholePage,
      );
      setViewport(tester, const Size(360, 640));
      await pumpViewer(tester);
      await openView(tester);
      await tapPanel(tester, 'reader_reset');
      await tester.pump();
      expect(views[Orientation.portrait], const PdfViewSettings());
      expect(params(tester).paging, isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the Aa button meets the tap target guidelines', (
      tester,
    ) async {
      await pumpViewer(tester);
      final button = tester.getSize(
        find.byKey(const ValueKey('reader_settings')),
      );
      expect(button.width, greaterThanOrEqualTo(48));
      expect(button.height, greaterThanOrEqualTo(48));
      expect(find.byTooltip('View'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    // #4904: Page color (Original / Sepia / Dark) and Trim margins.
    testWidgets(
      'each page color applies its filter over pdfrx pages and is kept',
      (tester) async {
        setViewport(tester, const Size(360, 640));
        await pumpViewer(tester);
        expect(params(tester).pageImageColorFilter, isNull);
        expect(
          params(tester).backgroundColor,
          pdfPageBackdropColor(PdfPageColor.original),
        );

        await openView(tester);
        expect(find.byType(QuarkReaderPdfPageColorControl), findsOneWidget);

        await tapPanel(tester, 'reader_pdf_color_sepia');
        expect(
          params(tester).pageImageColorFilter,
          pdfPageColorFilter(PdfPageColor.sepia),
        );
        expect(
          params(tester).backgroundColor,
          pdfPageBackdropColor(PdfPageColor.sepia),
        );
        expect(views[Orientation.portrait]?.pageColor, PdfPageColor.sepia);

        await tapPanel(tester, 'reader_pdf_color_dark');
        expect(
          params(tester).pageImageColorFilter,
          pdfPageColorFilter(PdfPageColor.dark),
        );
        expect(
          params(tester).backgroundColor,
          pdfPageBackdropColor(PdfPageColor.dark),
        );
        expect(views[Orientation.portrait]?.pageColor, PdfPageColor.dark);

        await tapPanel(tester, 'reader_pdf_color_original');
        expect(params(tester).pageImageColorFilter, isNull);
        expect(views[Orientation.portrait]?.pageColor, PdfPageColor.original);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'enabling Trim margins visibly changes the layout region and settles off '
      'the first frame',
      (tester) async {
        const viewport = Size(360, 640);
        setViewport(tester, viewport);
        final ctrl = reader();
        await pumpPage(
          tester,
          PdfViewerPage(
            filePath: 'papers/report.pdf',
            name: 'report.pdf',
            controller: ctrl,
            loadTipsSeen: () => true,
          ),
        );

        final fakePages = [for (var n = 1; n <= 4; n++) _FakePdfPage(n)];
        PdfPageLayout resolveCurrent() => params(tester).layoutStrategy.resolve(
          PdfPageLayoutContext(pages: fakePages, viewport: viewport),
        );

        final before = resolveCurrent();

        await openView(tester);
        await tapPanel(tester, 'reader_pdf_trim_margins');
        expect(views[Orientation.portrait]?.trimMargins, isTrue);

        // Before measurement finishes (off the first frame), pages stay
        // untrimmed and the reader is never blocked loading.
        expect(ctrl.isLoading, isFalse);
        expect(resolveCurrent().pageLayouts[1], before.pageLayouts[1]);

        // Once the background measurement settles, the visible region zooms to
        // crop white borders while outlier page 1 remains whole.
        ctrl.setMarginTrim(
          PdfMarginTrim(
            odd: const PdfPageBounds(
              left: 0.20,
              top: 0.10,
              right: 0.90,
              bottom: 0.90,
            ),
            even: const PdfPageBounds(
              left: 0.10,
              top: 0.10,
              right: 0.80,
              bottom: 0.90,
            ),
            outlierPages: const {1},
          ),
        );
        await tester.pump();

        expect(
          params(tester).layoutStrategy,
          isA<PdfTrimmedSequentialLayout>(),
        );
        final after = resolveCurrent();
        expect(
          after.pageLayouts[1].width,
          greaterThan(before.pageLayouts[1].width * 1.3),
        );
        expect(after.pageLayouts[1].left, lessThan(0));
        // Outlier page 1 stays whole inside the viewport.
        expect(after.pageLayouts[0].left, greaterThanOrEqualTo(0));
        expect(after.pageLayouts[0].right, lessThanOrEqualTo(viewport.width));

        // Turning Trim margins off restores the untrimmed region.
        await tapPanel(tester, 'reader_pdf_trim_margins');
        expect(views[Orientation.portrait]?.trimMargins, isFalse);
        expect(resolveCurrent().pageLayouts[1], before.pageLayouts[1]);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  // #4715: a saved version is bytes in memory with no path behind it.
  testWidgets('shows bytes it was handed, with nothing to download', (
    tester,
  ) async {
    final bytes = Uint8List.fromList('%PDF-1.4'.codeUnits);
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewerPage.bytes(bytes: bytes, name: 'report.pdf'),
      ),
    );

    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_reader_menu')), findsNothing);
    expect(find.byKey(const ValueKey('reader_contents')), findsNothing);
    expect(find.byKey(const ValueKey('reader_search')), findsNothing);
    final ref =
        tester.widget<PdfViewer>(find.byType(PdfViewer)).documentRef
            as PdfDocumentRefData;
    expect(ref.data, same(bytes));
    expect(find.byKey(const ValueKey('reader_tips_overlay')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  group('reading tips (#4916)', () {
    final overlay = find.byKey(const ValueKey('reader_tips_overlay'));

    testWidgets('shows PDF areas on first open without Aa callout, dismisses '
        'on tap, and stays hidden on second open', (tester) async {
      var seen = false;
      Future<void> open() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
            home: PdfViewerPage(
              filePath: 'papers/report.pdf',
              name: 'report.pdf',
              controller: reader(),
              loadTipsSeen: () => seen,
              saveTipsSeen: (value) async => seen = value,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(QuarkReaderTips.fadeDuration);
      }

      await open();
      expect(overlay, findsOneWidget);
      expect(
        find.byKey(const ValueKey('reader_tips_appearance')),
        findsNothing,
      );
      for (final area in ReaderConfig.pdfTipAreas) {
        expect(find.text(area.label), findsOneWidget);
      }

      await tester.tap(overlay);
      await tester.pump();
      await tester.pump(QuarkReaderTips.fadeDuration);
      await tester.pump(QuarkReaderTips.fadeDuration);
      await tester.pump();
      expect(overlay, findsNothing);
      expect(seen, isTrue);

      await tester.pumpWidget(const SizedBox());
      await open();
      expect(overlay, findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('screen reader suppresses PDF overlay and announces once', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      var seen = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: PdfViewerPage(
            filePath: 'papers/report.pdf',
            name: 'report.pdf',
            controller: reader(),
            loadTipsSeen: () => seen,
            saveTipsSeen: (value) async => seen = value,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(overlay, findsNothing);
      expect(seen, isTrue);
      final announcements = tester.takeAnnouncements();
      expect(announcements, hasLength(1));
      expect(
        announcements.single.message,
        QuarkReaderTips.announcementFor(
          areas: ReaderConfig.pdfTipAreas,
          showAppearanceCallout: false,
        ),
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('contents, page thumbnails, go to page, search, selection (#4905)', () {
    late ParsedFixturePdf outlinedPdf;
    late ParsedFixturePdf scannedPdf;
    late List<PdfLocator> jumpedLocators;

    setUp(() {
      outlinedPdf = ParsedFixturePdf.parse(buildOutlinedTextPdfBytes());
      scannedPdf = ParsedFixturePdf.parse(buildScannedImageOnlyPdfBytes());
      jumpedLocators = [];
    });

    PdfReaderController fixtureReader(ParsedFixturePdf fixture) =>
        PdfReaderController(
          listAnnotations: (_, {serial}) async => const [],
          path: 'papers/fixture.pdf',
          saveDelay: const Duration(hours: 1),
          searchDebounce: const Duration(milliseconds: 5),
          initialPageCount: fixture.pageCount,
          loadViewSettings: (orientation) =>
              views[orientation] ?? const PdfViewSettings(),
          saveViewSettings: (orientation, settings) async {
            views[orientation] = settings;
            kept.add((orientation, settings));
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
          loadDeviceName: () async => 'This phone',
          loadOutline: () async => fixture.contents,
          searchPdf: fixture.search,
          jumpToLocator: (target) async => jumpedLocators.add(target),
          jumpToMatch: (match) async =>
              jumpedLocators.add(PdfLocator(page: match.pageNumber)),
        );

    Future<PdfReaderController> pumpFixture(
      WidgetTester tester,
      ParsedFixturePdf fixture, {
      PdfLocator startAt = const PdfLocator(page: 1, offset: 0.3),
    }) async {
      final controller = fixtureReader(fixture);
      await pumpPage(
        tester,
        PdfViewerPage(
          filePath: 'papers/fixture.pdf',
          name: 'fixture.pdf',
          controller: controller,
          loadTipsSeen: () => true,
          thumbnailBuilder: (context, pageNumber) =>
              Center(child: Text('Thumb $pageNumber')),
        ),
      );
      controller.showPlace(startAt, fixture.pageCount);
      await tester.pump();
      return controller;
    }

    testWidgets(
      'outlined PDF opens Contents outline, jumps, shows Back chip, and restores exact locator',
      (tester) async {
        final controller = await pumpFixture(tester, outlinedPdf);

        await tester.tap(find.byKey(const ValueKey('reader_contents')));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('book_contents_panel')),
          findsOneWidget,
        );
        expect(find.text('Part One'), findsOneWidget);
        expect(find.text('Appendix'), findsOneWidget);

        // Tap Appendix (entry 3 in flattened order: Part One, Chapter One, Chapter Two, Appendix).
        await tester.tap(find.byKey(const ValueKey('book_contents_entry_3')));
        await tester.pump();
        expect(find.byKey(const ValueKey('book_contents_panel')), findsNothing);
        expect(controller.page, 3);
        expect(find.text('Back to page 1'), findsOneWidget);

        // Open Contents again, switch to Pages tab, and jump via a page thumbnail.
        await tester.tap(find.byKey(const ValueKey('reader_contents')));
        await tester.pump();
        expect(find.text('Back to page 1'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('book_contents_tab_pages')));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('book_page_thumbnails_grid')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('book_page_thumbnail_2')));
        await tester.pump();
        expect(controller.page, 2);
        expect(find.text('Back to page 3'), findsOneWidget);

        // Back returns to page 3, then restores exact origin PdfLocator on page 1.
        await tester.tap(find.byKey(const ValueKey('book_back')));
        await tester.pump();
        expect(controller.page, 3);
        expect(find.text('Back to page 1'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('book_back')));
        await tester.pump();
        expect(
          controller.currentLocator,
          const PdfLocator(page: 1, offset: 0.3),
        );
        expect(jumpedLocators.last, const PdfLocator(page: 1, offset: 0.3));
        expect(find.byKey(const ValueKey('book_back')), findsNothing);

        await tester.pumpWidget(const SizedBox());
        controller.dispose();
      },
    );

    testWidgets(
      'PDF without outline opens straight to Page thumbnails and Go to page',
      (tester) async {
        final controller = await pumpFixture(tester, scannedPdf);

        await tester.tap(find.byKey(const ValueKey('reader_contents')));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('book_contents_panel')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_page_thumbnails_grid')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('book_contents_empty')), findsNothing);
        expect(
          find.byKey(const ValueKey('book_contents_tab_outline')),
          findsNothing,
        );

        // Go to page 2 via input + Go button.
        await tester.enterText(
          find.byKey(const ValueKey('book_go_to_page_field')),
          '2',
        );
        await tester.tap(find.byKey(const ValueKey('book_go_to_page_submit')));
        await tester.pump();
        expect(controller.page, 2);
        expect(find.byKey(const ValueKey('book_contents_panel')), findsNothing);
        expect(find.text('Back to page 1'), findsOneWidget);

        // Dismiss Back chip.
        await tester.tap(find.byKey(const ValueKey('book_back_dismiss')));
        await tester.pump();
        expect(find.byKey(const ValueKey('book_back')), findsNothing);

        await tester.pumpWidget(const SizedBox());
        controller.dispose();
      },
    );

    testWidgets('scrubber jump records jump history and shows Back chip', (
      tester,
    ) async {
      final controller = await pumpFixture(tester, outlinedPdf);

      await tester.tap(find.byKey(const ValueKey('book_scrubber_next')));
      await tester.pump();
      expect(controller.page, 2);
      expect(find.text('Back to page 1'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });

    testWidgets(
      'search lists matches grouped by page, steps through matches, and handles scanned PDF',
      (tester) async {
        final controller = await pumpFixture(tester, outlinedPdf);

        await tester.tap(find.byKey(const ValueKey('reader_search')));
        await tester.pump();
        expect(find.byKey(const ValueKey('book_search_panel')), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('book_search_field')),
          'treasure',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump();
        await tester.pump();

        expect(find.text('3 matches'), findsOneWidget);
        expect(find.text('Page 1'), findsOneWidget);
        expect(find.text('Page 2'), findsOneWidget);
        expect(find.text('Page 3'), findsOneWidget);

        // Tap second match (Page 2): closes panel, shows stepper and Back chip.
        await tester.tap(find.byKey(const ValueKey('book_search_result_1')));
        await tester.pump();
        expect(find.byKey(const ValueKey('book_search_panel')), findsNothing);
        expect(
          find.byKey(const ValueKey('book_search_stepper')),
          findsOneWidget,
        );
        expect(find.text('2 of 3'), findsOneWidget);
        expect(find.text('Back to page 1'), findsOneWidget);

        // Next match steps to 3 of 3.
        await tester.tap(find.byKey(const ValueKey('book_search_next')));
        await tester.pump();
        expect(find.text('3 of 3'), findsOneWidget);
        expect(controller.page, 3);

        // Dismiss clears search and hides stepper.
        await tester.tap(find.byKey(const ValueKey('book_search_dismiss')));
        await tester.pump();
        expect(find.byKey(const ValueKey('book_search_stepper')), findsNothing);

        await tester.pumpWidget(const SizedBox());
        controller.dispose();

        // Now verify scanned PDF shows "This PDF has no searchable text".
        final scannedController = await pumpFixture(tester, scannedPdf);
        await tester.tap(find.byKey(const ValueKey('reader_search')));
        await tester.pump();
        await tester.enterText(
          find.byKey(const ValueKey('book_search_field')),
          'treasure',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump();
        await tester.pump();

        expect(find.text('This PDF has no searchable text'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        scannedController.dispose();
      },
    );

    testWidgets(
      'text selection enables menu with Copy, hides menu on scanned PDF, and suppresses bar toggle while selecting',
      (tester) async {
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                copiedText = (call.arguments as Map)['text'] as String?;
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null),
        );

        final controller = await pumpFixture(tester, outlinedPdf);
        final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
        final context = tester.element(find.byType(PdfViewer));

        expect(viewer.params.textSelectionParams?.enabled, isTrue);
        expect(
          viewer.params.textSelectionParams?.showContextMenuAutomatically,
          isTrue,
        );
        expect(viewer.params.pagePaintCallbacks, isNotEmpty);

        // Active text selection suppresses center-tap bar toggle.
        final activeDelegate = _FakePdfSelectionDelegate(
          hasSelectedText: true,
          selectedText: 'Treasure map',
        );
        viewer.params.textSelectionParams!.onTextSelectionChange!(
          activeDelegate,
        );
        await tester.pump();

        final middle = tester.getCenter(find.byType(QuarkBookTapRegion));
        await tester.tapAt(middle);
        await tester.pump();
        expect(find.byKey(const ValueKey('book_reader_menu')), findsOneWidget);

        // Scanned PDF (no selected text) builds no menu.
        final emptyDelegate = _FakePdfSelectionDelegate(
          hasSelectedText: false,
          selectedText: '',
        );
        final noMenu = viewer.params.buildContextMenu!(
          context,
          PdfViewerContextMenuBuilderParams(
            isTextSelectionEnabled: true,
            anchorA: const Offset(100, 100),
            textSelectionDelegate: emptyDelegate,
            dismissContextMenu: () {},
            contextMenuFor: PdfViewerPart.selectedText,
          ),
        );
        expect(noMenu, isNull);

        // Active text selection builds QuarkBookSelectionMenu with Copy.
        var dismissed = false;
        final menu = viewer.params.buildContextMenu!(
          context,
          PdfViewerContextMenuBuilderParams(
            isTextSelectionEnabled: true,
            anchorA: const Offset(100, 100),
            textSelectionDelegate: activeDelegate,
            dismissContextMenu: () => dismissed = true,
            contextMenuFor: PdfViewerPart.selectedText,
          ),
        );
        expect(menu, isNotNull);

        await tester.pumpWidget(MaterialApp(home: Scaffold(body: menu)));
        expect(
          find.byKey(const ValueKey('book_selection_menu')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('book_selection_action_copy')),
        );
        await tester.pump();

        expect(copiedText, 'Treasure map');
        expect(dismissed, isTrue);
        expect(activeDelegate.cleared, isTrue);

        await tester.pumpWidget(const SizedBox());
        controller.dispose();
      },
    );
  });

  group('bookmarks, highlights, and notebook (#4906)', () {
    late List<ReadingAnnotation> savedMarks;

    setUp(() => savedMarks = []);

    PdfReaderController marksReader({
      List<ReadingAnnotation> stored = const [],
    }) => PdfReaderController(
      path: 'papers/report.pdf',
      saveDelay: const Duration(hours: 1),
      loadViewSettings: (_) => const PdfViewSettings(),
      saveViewSettings: (_, _) async {},
      loadReadingState: (_, {serial}) async => const ReadingState(),
      saveReadingState:
          (
            _, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => const ReadingState(),
      loadDeviceName: () async => 'This phone',
      listAnnotations: (_, {serial}) async => stored,
      saveAnnotation: (mark) async {
        savedMarks.add(mark);
        return mark;
      },
      deleteAnnotation: (_) async {},
      generateId: () => 'mark-1',
    );

    Future<PdfReaderController> pumpMarks(
      WidgetTester tester, {
      List<ReadingAnnotation> stored = const [],
      bool openNotebook = false,
    }) async {
      final controller = marksReader(stored: stored);
      addTearDown(controller.dispose);
      await pumpPage(
        tester,
        PdfViewerPage(
          filePath: 'papers/report.pdf',
          name: 'report.pdf',
          openNotebook: openNotebook,
          controller: controller,
          loadTipsSeen: () => true,
        ),
      );
      return controller;
    }

    testWidgets('the bar bookmarks the page showing', (tester) async {
      final controller = await pumpMarks(tester);
      controller.showPlace(const PdfLocator(page: 5), 10);
      await tester.pump();
      expect(
        tester
            .widget<QuarkBarIconButton>(
              find.byKey(const ValueKey('reader_bookmark')),
            )
            .selected,
        isFalse,
      );
      await tester.tap(find.byKey(const ValueKey('reader_bookmark')));
      await tester.pump();
      expect(savedMarks.single.kind, ReadingAnnotationKind.bookmark);
      expect(PdfLocator.parse(savedMarks.single.startLocator)?.page, 5);
      expect(
        tester
            .widget<QuarkBarIconButton>(
              find.byKey(const ValueKey('reader_bookmark')),
            )
            .selected,
        isTrue,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the Notebook lists the PDF marks by page', (tester) async {
      await pumpMarks(
        tester,
        stored: [
          ReadingAnnotation(
            id: 'h',
            relPath: 'papers/report.pdf',
            kind: ReadingAnnotationKind.highlight,
            startLocator: const PdfTextLocator(
              page: 2,
              offset: 0,
              rects: [Rect.fromLTRB(0.1, 0.1, 0.9, 0.12)],
            ).encode(),
            endLocator: const PdfTextLocator(page: 2, offset: 9).encode(),
            excerpt: 'kept words',
          ),
        ],
      );
      await tester.tap(find.byKey(const ValueKey('reader_notebook')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final notebook = tester.widget<QuarkBookNotebook>(
        find.byType(QuarkBookNotebook),
      );
      expect(notebook.isOpen, isTrue);
      expect(notebook.entries.single.chapterTitle, 'Page 2');
      expect(find.text('kept words'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    // #5454: the Books page's Notes tab opens a PDF this way.
    testWidgets('a PDF opened at its notebook shows it with the marks', (
      tester,
    ) async {
      await pumpMarks(
        tester,
        openNotebook: true,
        stored: [
          ReadingAnnotation(
            id: 'b',
            relPath: 'papers/report.pdf',
            kind: ReadingAnnotationKind.bookmark,
            startLocator: const PdfLocator(page: 3).encode(),
          ),
        ],
      );
      await tester.pump(const Duration(milliseconds: 500));
      final notebook = tester.widget<QuarkBookNotebook>(
        find.byType(QuarkBookNotebook),
      );
      expect(notebook.isOpen, isTrue);
      expect(notebook.entries.single.chapterTitle, 'Page 3');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('selected text offers Highlight and Note', (tester) async {
      await pumpMarks(tester);
      final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
      final context = tester.element(find.byType(PdfViewer));
      expect(viewer.params.pagePaintCallbacks, hasLength(2));
      final menu = viewer.params.buildContextMenu!(
        context,
        PdfViewerContextMenuBuilderParams(
          isTextSelectionEnabled: true,
          anchorA: const Offset(100, 100),
          textSelectionDelegate: _FakePdfSelectionDelegate(
            hasSelectedText: true,
            selectedText: 'Treasure map',
          ),
          dismissContextMenu: () {},
          contextMenuFor: PdfViewerPart.selectedText,
        ),
      );
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: menu)));
      expect(
        find.byKey(const ValueKey('book_selection_action_highlight')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('book_selection_action_note')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });
}

class _FakePdfSelectionDelegate
    implements PdfTextSelectionDelegate, PdfTextSelectionWithCachedText {
  _FakePdfSelectionDelegate({
    required this.hasSelectedText,
    required this.selectedText,
  });

  @override
  final bool hasSelectedText;

  final String selectedText;

  bool cleared = false;

  @override
  String? get selectedTextIfLoaded => hasSelectedText ? selectedText : '';

  @override
  bool get isTextSelectionEnabled => true;

  @override
  bool get isCopyAllowed => true;

  @override
  bool get isSelectingAllText => false;

  @override
  PdfTextSelectionRange? get textSelectionPointRange => null;

  @override
  Future<String> getSelectedText() async => selectedText;

  @override
  Future<List<PdfPageTextRange>> getSelectedTextRanges() async => const [];

  @override
  Future<bool> copyTextSelection() async => true;

  @override
  Future<void> clearTextSelection() async {
    cleared = true;
  }

  @override
  Future<void> selectAllText() async {}

  @override
  Future<void> selectWord(Offset position) async {}

  @override
  Future<void> setTextSelectionPointRange(PdfTextSelectionRange range) async {}

  @override
  PdfViewerCoordinateConverter get doc2local =>
      throw UnimplementedError('not used in selection menu test');
}

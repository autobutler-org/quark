import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/pdf_viewer_page.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/widgets/book_reader/book_resume_notice.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_file_picker_platform.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

// pdfrx draws the pages on every platform (#4902). These run off web, so
// "Open in the browser's viewer" is never offered here.
void main() {
  /// A reader whose services are fakes: a saved place on page 3 of a PDF
  /// last read on [savedOn], seen from a device called "This phone".
  PdfReaderController reader({
    String path = 'papers/report.pdf',
    String? serial,
    String savedOn = 'This phone',
  }) => PdfReaderController(
    path: path,
    serial: serial,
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

  Future<void> pumpViewer(WidgetTester tester, {String? serial}) => pumpPage(
    tester,
    PdfViewerPage(
      filePath: 'papers/report.pdf',
      name: 'report.pdf',
      serial: serial,
      controller: reader(serial: serial),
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
    expect(ref.uri.path, '/api/v0/files/download');
    expect(ref.uri.queryParameters, {'filePath': 'papers/report.pdf'});
    expect(ref.preferRangeAccess, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('has pdfrx\'s scroll thumb and full-speed wheel scrolling', (
    tester,
  ) async {
    await pumpViewer(tester);
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
    final context = tester.element(find.byType(PdfViewer));

    final overlays = viewer.params.viewerOverlayBuilder!(
      context,
      const Size(360, 640),
      (_) => false,
    );
    final thumb = overlays.single as PdfViewerScrollThumb;
    expect(thumb.controller, same(viewer.controller));
    expect(thumb.orientation, ScrollbarOrientation.right);
    expect(viewer.params.scrollByMouseWheel, 1);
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
    final ref =
        tester.widget<PdfViewer>(find.byType(PdfViewer)).documentRef
            as PdfDocumentRefData;
    expect(ref.data, same(bytes));
    await tester.pumpWidget(const SizedBox());
  });
}

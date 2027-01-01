import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/send_copy_controller.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/document_editor/document_more_sheet.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// #5897: a file is shared from the page showing it.
void main() {
  setUp(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = () =>
        MockClient((_) async => http.Response('{"error": "no"}', 403));
    downloadCopyToSend =
        (
          path, {
          serial,
          required fileName,
          format,
          abortTrigger,
          onProgress,
        }) async => SendableCopy(path: '/tmp/x/$fileName');
  });
  tearDown(() {
    downloadCopyToSend = FilesService.downloadForSending;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  final share = find.byKey(const ValueKey('file_share'));

  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
      home: Material(child: child),
    ),
  );

  testWidgets('the bar opens the share sheet for the file, edits saved first', (
    tester,
  ) async {
    var stored = false;
    var storing = 0;
    await pump(
      tester,
      FileRouteChrome(
        filePath: 'notes/plan.txt',
        deviceSerial: 's1',
        beforeSharing: () async {
          storing++;
          return stored;
        },
        body: const SizedBox(),
      ),
    );
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(storing, 1);
    expect(find.text('Share plan.txt'), findsNothing);

    stored = true;
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(find.text('Share plan.txt'), findsOneWidget);
  });

  testWidgets('the fullest viewer bar fits a phone', (tester) async {
    setViewport(tester, const Size(360, 640));
    await pump(
      tester,
      FileRouteChrome(
        filePath: 'talks/A long name for a presentation.pptx',
        actions: [
          for (final label in ['Present', 'Open as Quark slides'])
            QuarkBarChip(
              icon: QuarkIcons.slideshow,
              label: label,
              onPressed: () {},
            ),
          for (final tooltip in ['Properties', 'Download'])
            QuarkBarIconButton(
              icon: QuarkIcons.info_outline,
              tooltip: tooltip,
              onPressed: () {},
            ),
        ],
        body: const SizedBox(),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getRect(share).right, lessThanOrEqualTo(360));
  });

  testWidgets('a page with Share in a menu has none in the bar', (
    tester,
  ) async {
    var shared = 0;
    await pump(
      tester,
      FileRouteChrome(
        filePath: 'books/a.epub',
        showsShare: false,
        actions: [
          BookReaderMenu(
            onDownload: () {},
            onShare: () => shared++,
            saveOfflineLabel: '',
            removeOfflineLabel: '',
          ),
        ],
        body: const SizedBox(),
      ),
    );
    expect(share, findsNothing);
    await tester.tap(find.byKey(const ValueKey('book_reader_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_reader_share')));
    await tester.pumpAndSettle();
    expect(shared, 1);
  });

  testWidgets("a phone's document has Share under More", (tester) async {
    var shared = 0;
    await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showQuarkSheet<void>(
            context,
            title: 'More',
            builder: (_) => DocumentMoreSheet(
              showDocumentDetails: false,
              onSave: null,
              autoSave: ValueNotifier(true),
              onAutoSaveChanged: (_) {},
              darkPage: ValueNotifier(false),
              onToggleDarkPage: () {},
              wordCount: ValueNotifier(0),
              onShare: () => shared++,
              onDownload: () {},
              downloadLabel: 'Download as Word',
              onOtherFormats: () {},
              onPrint: () {},
            ),
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('document_more_share')));
    await tester.pumpAndSettle();
    expect(shared, 1);
    expect(find.text('More'), findsNothing);
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';
import '../support/fake_file_picker_platform.dart';
import '../support/fake_quark_http.dart';
import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' as tap;

/// #5875: a download is a file other apps open, with no question first and a
/// Change afterward.
void main() {
  setUpAll(mockSecureStorage);

  /// Every save asked for, as `path > file name (format)`.
  late List<String> saves;

  /// What the next saves do instead of landing.
  Object? failure;
  var canceled = false;
  var pdfShowsAll = true;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    saves = [];
    failure = null;
    canceled = false;
    pdfShowsAll = true;
    saveDownloadedCopy =
        (
          path, {
          serial,
          required fileName,
          CopyFormat? format,
          document,
          tab,
          onPdfChecked,
        }) async {
          saves.add(
            '${serial ?? ''}:$path > $fileName (${format?.name})'
            '${tab == null ? '' : ' tab $tab'}',
          );
          if (format == CopyFormat.pdf) onPdfChecked?.call(pdfShowsAll);
          if (failure case final failure?) throw failure;
          return canceled ? null : (savedAt: '/me', locationKept: false);
        };
  });

  tearDown(() {
    saveDownloadedCopy = FilesService.saveCopy;
  });

  Future<void> pump(
    WidgetTester tester,
    Future<void> Function(BuildContext context) download,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => download(context),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> go(WidgetTester tester) async {
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
  }

  Future<void> change(WidgetTester tester, CopyFormat format) async {
    await tester.tap(find.text('Change'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('copy_format_${format.name}')));
    await tester.pumpAndSettle();
  }

  for (final (path, saved, message) in [
    ('a/Trip.v2.qdoc', 'Trip.v2.docx (word)', 'Saved as Word'),
    ('a/Budget.qsheet', 'Budget.xlsx (excel)', 'Saved as Excel'),
    ('a/Talk.qslide', 'Talk.pptx (powerPoint)', 'Saved as PowerPoint'),
  ]) {
    testWidgets('$path saves without asking', (tester) async {
      await pump(tester, (c) => downloadCopy(c, path: path, serial: 'usb1'));
      await go(tester);
      expect(saves, ['usb1:$path > $saved']);
      expect(find.text(message), findsOneWidget);
    });
  }

  testWidgets('Change saves again and is remembered for that kind', (
    tester,
  ) async {
    await pump(tester, (c) => downloadCopy(c, path: 'Trip.qdoc', serial: null));
    await go(tester);
    await tester.tap(find.text('Change'));
    await tester.pumpAndSettle();
    expect(find.text('Quark file, to open in another Quark'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('copy_format_text')));
    await tester.pumpAndSettle();

    expect(saves.last, ':Trip.qdoc > Trip.txt (text)');
    expect(find.text('Saved as plain text'), findsOneWidget);

    await AppSettings.instance.load();
    expect(
      AppSettings.instance.downloadFormatFor('Other.QDOC'),
      CopyFormat.text,
    );
    expect(
      AppSettings.instance.downloadFormatFor('Budget.qsheet'),
      CopyFormat.excel,
    );
    expect(AppSettings.instance.downloadFormatFor('photo.jpg'), isNull);
  });

  testWidgets('a failure says why and offers another format', (tester) async {
    failure = const ApiException(500, 'export');
    await pump(tester, (c) => downloadCopy(c, path: 'Trip.qdoc', serial: null));
    await go(tester);
    expect(
      find.text(Errors.message(failure!, 'download the file')),
      findsOneWidget,
    );

    failure = null;
    await change(tester, CopyFormat.pdf);
    expect(saves.last, ':Trip.qdoc > Trip.pdf (pdf)');
    expect(find.text('Saved as PDF'), findsOneWidget);
  });

  for (final (format, saved, message) in [
    (CopyFormat.markdown, 'Trip.md', 'Saved as Markdown'),
    (CopyFormat.html, 'Trip.html', 'Saved as a web page'),
  ]) {
    testWidgets('Change offers ${format.label} for a document (#6095)', (
      tester,
    ) async {
      await pump(
        tester,
        (c) => downloadCopy(c, path: 'Trip.qdoc', serial: null),
      );
      await go(tester);
      await change(tester, format);
      expect(saves.last, ':Trip.qdoc > $saved (${format.name})');
      expect(find.text(message), findsOneWidget);
      expect(AppSettings.instance.downloadFormatFor('Other.qdoc'), format);
    });
  }

  testWidgets('a Quark too old for the format says so and keeps Change', (
    tester,
  ) async {
    await AppSettings.instance.setDownloadFormat(
      'Trip.qdoc',
      CopyFormat.markdown,
    );
    failure = const ApiException(404, 'export');
    await pump(tester, (c) => downloadCopy(c, path: 'Trip.qdoc', serial: null));
    await go(tester);
    expect(saves.single, ':Trip.qdoc > Trip.md (markdown)');
    expect(
      find.text(
        "Couldn't save as Markdown. This Quark may need an update, or tap "
        'Change to pick another format.',
      ),
      findsOneWidget,
    );

    failure = null;
    await change(tester, CopyFormat.word);
    expect(saves.last, ':Trip.qdoc > Trip.docx (word)');
    expect(find.text('Saved as Word'), findsOneWidget);
  });

  testWidgets('a PDF that cannot show every character says so', (tester) async {
    pdfShowsAll = false;
    await pump(tester, (c) => downloadCopy(c, path: 'Trip.qdoc', serial: null));
    await go(tester);
    expect(find.text('Saved as Word'), findsOneWidget);

    await change(tester, CopyFormat.pdf);
    expect(
      find.text('Saved as PDF, but some characters won’t show in it'),
      findsOneWidget,
    );
    expect(find.text('Change'), findsOneWidget);
  });

  testWidgets('a canceled save says nothing', (tester) async {
    canceled = true;
    await pump(tester, (c) => downloadCopy(c, path: 'Trip.qdoc', serial: null));
    await go(tester);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('edits that could not be stored stop the save', (tester) async {
    await pump(
      tester,
      (c) => downloadCopy(
        c,
        path: 'Trip.qdoc',
        serial: null,
        beforeSaving: () async => false,
      ),
    );
    await go(tester);
    expect(saves, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('Files and the viewers download this way', (tester) async {
    const node = FileNode(
      name: 'Trip.qdoc',
      size: 1,
      isDir: false,
      deviceName: '',
      devicePath: '',
      deviceSerial: '',
      dirPath: 'a/Trip.qdoc',
    );
    await pump(tester, (c) async {
      final outcome =
          await FileBrowserController(
            saveNode: ({required node}) => throw StateError('saved as stored'),
          ).handleFileAction(
            node: node,
            action: FileMenuAction.download,
            context: c,
          );
      expect(outcome, isNull);
      if (!c.mounted) return;
      await downloadViewedFile(
        c,
        path: 'a/Trip.qdoc',
        serial: null,
        name: 'Trip',
      );
    });
    await go(tester);
    expect(saves, hasLength(2));
    expect(saves.toSet().single, endsWith('a/Trip.qdoc > Trip.docx (word)'));
  });

  group('Download as and Other formats (#6095)', () {
    test('the label names the remembered format', () async {
      expect(downloadLabelFor('a/Trip.qdoc'), 'Download as Word');
      expect(downloadLabelFor('Budget.qsheet'), 'Download as Excel');
      expect(downloadLabelFor('Talk.qslide'), 'Download as PowerPoint');
      expect(downloadLabelFor('photo.jpg'), 'Download');

      await AppSettings.instance.setDownloadFormat('x.qdoc', CopyFormat.text);
      expect(downloadLabelFor('a/Trip.qdoc'), 'Download as Plain text');
      expect(downloadLabelFor('Budget.qsheet'), 'Download as Excel');
    });

    testWidgets('Other formats lists them all, saves and remembers the pick', (
      tester,
    ) async {
      final revision = AppSettings.instance.downloadFormatRevision.value;
      await pump(
        tester,
        (c) => downloadCopyInOtherFormat(c, path: 'a/Trip.qdoc', serial: null),
      );
      await go(tester);
      expect(saves, isEmpty);
      for (final format in CopyFormat.forDownload('Trip.qdoc')) {
        expect(
          tester
              .widget<ListTile>(
                find.byKey(ValueKey('copy_format_${format.name}')),
              )
              .selected,
          format == CopyFormat.word,
        );
      }
      await tester.tap(find.byKey(const ValueKey('copy_format_text')));
      await tester.pumpAndSettle();

      expect(saves, [':a/Trip.qdoc > Trip.txt (text)']);
      expect(find.text('Saved as plain text'), findsOneWidget);
      expect(find.text('Change'), findsOneWidget);
      expect(downloadLabelFor('Other.qdoc'), 'Download as Plain text');
      expect(
        AppSettings.instance.downloadFormatRevision.value,
        greaterThan(revision),
      );
    });

    testWidgets('the list fits a phone, every row a full tap target', (
      tester,
    ) async {
      tap.setViewport(tester, tap.narrowViewport);
      await pump(
        tester,
        (c) => downloadCopyInOtherFormat(c, path: 'Trip.qdoc', serial: null),
      );
      await go(tester);
      for (final format in CopyFormat.forDownload('Trip.qdoc')) {
        final rect = tester.getRect(
          find.byKey(ValueKey('copy_format_${format.name}')),
        );
        expect(rect.top, greaterThanOrEqualTo(0), reason: format.name);
        expect(
          rect.bottom,
          lessThanOrEqualTo(tap.narrowViewport.height),
          reason: format.name,
        );
      }
      await tap.expectTapTargetGuidelines(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing the list saves nothing', (tester) async {
      await pump(
        tester,
        (c) =>
            downloadCopyInOtherFormat(c, path: 'Budget.qsheet', serial: null),
      );
      await go(tester);
      expect(find.byKey(const ValueKey('copy_format_quark')), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(saves, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
      expect(downloadLabelFor('Budget.qsheet'), 'Download as Excel');
    });

    testWidgets('a failure in the picked format still offers Change', (
      tester,
    ) async {
      failure = const ApiException(404, 'export');
      await pump(
        tester,
        (c) => downloadCopyInOtherFormat(c, path: 'Trip.qdoc', serial: null),
      );
      await go(tester);
      await tester.tap(find.byKey(const ValueKey('copy_format_text')));
      await tester.pumpAndSettle();
      expect(
        find.text(Errors.message(failure!, 'download the file')),
        findsOneWidget,
      );
      failure = null;
      await change(tester, CopyFormat.word);
      expect(saves.last, ':Trip.qdoc > Trip.docx (word)');
    });

    testWidgets("Files' Other formats asks first", (tester) async {
      const node = FileNode(
        name: 'Talk.qslide',
        size: 1,
        isDir: false,
        deviceName: '',
        devicePath: '',
        deviceSerial: 'usb1',
        dirPath: 'a/Talk.qslide',
      );
      await pump(tester, (c) async {
        await FileBrowserController(
          saveNode: ({required node}) => throw StateError('saved as stored'),
        ).handleFileAction(
          node: node,
          action: FileMenuAction.downloadOtherFormats,
          context: c,
        );
      });
      await go(tester);
      expect(saves, isEmpty);
      await tester.tap(find.byKey(const ValueKey('copy_format_quark')));
      await tester.pumpAndSettle();
      expect(saves, ['usb1:a/Talk.qslide > Talk.qslide (quark)']);
    });
  });

  group('CSV (#6095)', () {
    test('a spreadsheet downloads as CSV after Excel, and sends as before', () {
      expect(CopyFormat.forDownload('Budget.qsheet'), [
        CopyFormat.excel,
        CopyFormat.csv,
        CopyFormat.quark,
      ]);
      expect(CopyFormat.forSending('Budget.qsheet'), [
        CopyFormat.excel,
        CopyFormat.quark,
      ]);
      expect(CopyFormat.csv.nameFor('Budget.qsheet'), 'Budget.csv');
      expect(CopyFormat.csv.savedMessage, 'Saved as CSV');
    });

    testWidgets('saves the open tab and names it when there are others', (
      tester,
    ) async {
      await AppSettings.instance.setDownloadFormat(
        'Budget.qsheet',
        CopyFormat.csv,
      );
      await pump(
        tester,
        (c) => downloadCopy(
          c,
          path: 'a/Budget.qsheet',
          serial: null,
          openTab: () => (index: 1, name: 'Notes', count: 3),
        ),
      );
      await go(tester);
      expect(saves, [':a/Budget.qsheet > Budget.csv (csv) tab 1']);
      expect(find.text('Saved the Notes tab as CSV'), findsOneWidget);
      expect(find.text('Change'), findsOneWidget);
    });

    testWidgets('a workbook of one tab just says CSV', (tester) async {
      await AppSettings.instance.setDownloadFormat(
        'Budget.qsheet',
        CopyFormat.csv,
      );
      await pump(
        tester,
        (c) => downloadCopy(
          c,
          path: 'a/Budget.qsheet',
          serial: null,
          openTab: () => (index: 0, name: 'Sheet 1', count: 1),
        ),
      );
      await go(tester);
      expect(saves, [':a/Budget.qsheet > Budget.csv (csv) tab 0']);
      expect(find.text('Saved as CSV'), findsOneWidget);
    });

    testWidgets('Change to CSV asks the editor for the tab it shows', (
      tester,
    ) async {
      var selected = 0;
      await pump(
        tester,
        (c) => downloadCopy(
          c,
          path: 'a/Budget.qsheet',
          serial: null,
          openTab: () => (index: selected, name: 'Tab $selected', count: 2),
        ),
      );
      await go(tester);
      expect(saves.single, ':a/Budget.qsheet > Budget.xlsx (excel)');

      selected = 1;
      await change(tester, CopyFormat.csv);
      expect(saves.last, ':a/Budget.qsheet > Budget.csv (csv) tab 1');
      expect(find.text('Saved the Tab 1 tab as CSV'), findsOneWidget);
      expect(
        AppSettings.instance.downloadFormatFor('Other.qsheet'),
        CopyFormat.csv,
      );
    });

    testWidgets('from Files, with no tab open, the Quark picks the first', (
      tester,
    ) async {
      await AppSettings.instance.setDownloadFormat(
        'Budget.qsheet',
        CopyFormat.csv,
      );
      await pump(
        tester,
        (c) => downloadCopy(c, path: 'a/Budget.qsheet', serial: 'usb1'),
      );
      await go(tester);
      expect(saves, ['usb1:a/Budget.qsheet > Budget.csv (csv)']);
      expect(find.text('Saved as CSV'), findsOneWidget);
    });
  });

  group('CSV from the Quark (#6095)', () {
    useFakeQuark();

    /// What the Quark sends: a byte-order mark, then the tab.
    final csv = [0xEF, 0xBB, 0xBF, ...utf8.encode('Rent,1200\r\n')];

    late Directory saveDir;
    late FakeFilePickerPlatform picker;
    late FilePickerPlatform previousPicker;
    late List<Uri> exports;
    late bool quarkHasCsv;

    setUp(() async {
      saveDir = Directory.systemTemp.createTempSync('copy_download_csv');
      previousPicker = FilePickerPlatform.instance;
      picker = FakeFilePickerPlatform(saveDir);
      FilePickerPlatform.instance = picker;
      saveDownloadedCopy = FilesService.saveCopy;
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        sessionToken: 'a-token',
        mockStorage: false,
      );
      addTearDown(() => AppSettings.instance.setSessionToken(null));
      await AppSettings.instance.setDownloadFormat(
        'Budget.qsheet',
        CopyFormat.csv,
      );
      exports = [];
      quarkHasCsv = true;
      answerWith((request) {
        if (request.url.path.endsWith('/files/export/csv')) {
          exports.add(request.url);
          if (!quarkHasCsv) return http.Response('404 page not found', 404);
          return http.Response.bytes(csv, 200);
        }
        return http.Response('', 404);
      });
    });

    tearDown(() {
      FilePickerPlatform.instance = previousPicker;
      if (saveDir.existsSync()) saveDir.deleteSync(recursive: true);
    });

    Future<void> download(WidgetTester tester) async {
      late Future<void> pending;
      await pump(tester, (c) {
        pending = downloadCopy(
          c,
          path: 'a/Budget.qsheet',
          serial: 'usb1',
          openTab: () => (index: 2, name: 'Rent', count: 3),
        );
        return pending;
      });
      await tester.runAsync(() async {
        await tester.tap(find.text('go'));
        await pending;
      });
      await tester.pumpAndSettle();
    }

    testWidgets('asks for the open tab by its position', (tester) async {
      await download(tester);
      final (name, bytes) = (await tester.runAsync(
        () => picker.saved().timeout(const Duration(seconds: 5)),
      ))!;

      final url = exports.single;
      expect(url.queryParameters['filePath'], 'a/Budget.qsheet');
      expect(url.queryParameters['serial'], 'usb1');
      expect(url.queryParameters['tab'], '2');
      expect(name, 'Budget.csv');
      // The file keeps the byte-order mark that tells Excel it is UTF-8.
      expect(bytes, csv);
      expect(find.text('Saved the Rent tab as CSV'), findsOneWidget);
    });

    testWidgets('a Quark without CSV says so and offers another format', (
      tester,
    ) async {
      quarkHasCsv = false;
      await download(tester);

      expect(exports, hasLength(1));
      expect(
        find.text(
          Errors.saveCopy(
            const ApiException(404, ''),
            format: CopyFormat.csv.label,
            newFormat: true,
          ),
        ),
        findsOneWidget,
      );
      expect(find.text('Change'), findsOneWidget);
    });
  });

  group('online PDF download (#6036)', () {
    useFakeQuark();

    late Directory saveDir;
    late FakeFilePickerPlatform picker;
    late FilePickerPlatform previousPicker;
    late int downloads;
    late String qdocText;

    setUp(() async {
      saveDir = Directory.systemTemp.createTempSync('copy_download_pdf');
      previousPicker = FilePickerPlatform.instance;
      picker = FakeFilePickerPlatform(saveDir);
      FilePickerPlatform.instance = picker;
      saveDownloadedCopy = FilesService.saveCopy;
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        sessionToken: 'a-token',
        mockStorage: false,
      );
      addTearDown(() => AppSettings.instance.setSessionToken(null));
      await AppSettings.instance.setDownloadFormat('Trip.qdoc', CopyFormat.pdf);
      downloads = 0;
      qdocText = 'Hello world';
      answerWith((request) {
        if (request.url.path.endsWith('/files/download')) {
          downloads++;
          expect(request.url.queryParameters['filePath'], 'a/Trip.qdoc');
          expect(request.url.queryParameters['serial'], 'usb1');
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'ops': [
                  {'insert': '$qdocText\n'},
                ],
              }),
            ),
            200,
          );
        }
        return http.Response('', 404);
      });
    });

    tearDown(() {
      FilePickerPlatform.instance = previousPicker;
      if (saveDir.existsSync()) saveDir.deleteSync(recursive: true);
    });

    testWidgets('fetches the .qdoc only once when saving a PDF', (
      tester,
    ) async {
      late Future<void> pending;
      await pump(tester, (c) {
        pending = downloadCopy(c, path: 'a/Trip.qdoc', serial: 'usb1');
        return pending;
      });
      final (name, bytes) = (await tester.runAsync(() async {
        await tester.tap(find.text('go'));
        await pending;
        return picker.saved().timeout(const Duration(seconds: 5));
      }))!;
      await tester.pumpAndSettle();

      expect(downloads, 1);
      expect(name, 'Trip.pdf');
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
      expect(find.text('Saved as PDF'), findsOneWidget);
    });

    testWidgets(
      'warns about unsupported PDF characters in a single .qdoc fetch',
      (tester) async {
        qdocText = 'Dinner 中文';
        late Future<void> pending;
        await pump(tester, (c) {
          pending = downloadCopy(c, path: 'a/Trip.qdoc', serial: 'usb1');
          return pending;
        });
        await tester.runAsync(() async {
          await tester.tap(find.text('go'));
          await pending;
        });
        await tester.pumpAndSettle();

        expect(downloads, 1);
        expect(
          find.text('Saved as PDF, but some characters won’t show in it'),
          findsOneWidget,
        );
      },
    );
  });
}

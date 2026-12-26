import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/pages/spreadsheet_editor_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_file_picker_platform.dart';
import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #2696: the control bar exports every tab of the spreadsheet as one Excel
/// workbook, built by the Quark from the saved sheet and handed to the save
/// dialog.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Every request the editor made, as `METHOD path`, in order.
  late List<String> requests;

  /// What the export answers with.
  late http.Response Function() exportResponse;

  /// Answers every request, including the uploads that build their own
  /// client.
  late http.Client client;

  /// The desktop save dialog, and the folder its saves land in.
  late FakeFilePickerPlatform picker;
  late Directory saveDir;

  setUpAll(mockSecureStorage);

  setUp(() async {
    saveDir = Directory.systemTemp.createTempSync('export_save');
    picker = FakeFilePickerPlatform(saveDir);
    FilePickerPlatform.instance = picker;

    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.addHost(
      HostEntry(name: 'Test', hostAddress: 'http://localhost:8080'),
    );
    await AppSettings.instance.setSessionToken('a-token');

    requests = [];
    exportResponse = () => http.Response.bytes([1, 2, 3], 200);
    final sheet = jsonEncode({
      'tabs': [
        {
          'name': 'Sheet 1',
          'data': {
            'rows': [
              ['a'],
            ],
          },
        },
        {'name': 'Budget', 'data': <String, Object>{}},
      ],
    });
    client = MockClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      if (request.url.path.endsWith('/export/xlsx')) {
        expect(request.url.queryParameters['filePath'], 'money/budget.qsheet');
        return exportResponse();
      }
      if (request.url.path.endsWith('/download')) {
        return http.Response(sheet, 200);
      }
      return http.Response('{}', 200);
    });
    sharedHttpClientFactory = () => client;
    resetSharedHttpClient();
  });

  tearDown(() async {
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    resetSharedHttpClient();
    await AppSettings.instance.setSessionToken(null);
    saveDir.deleteSync(recursive: true);
  });

  Future<void> pumpEditor(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      const MaterialApp(
        home: SpreadsheetEditorPage(filePath: 'money/budget.qsheet'),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Taps the export button, from the More menu on a phone, and lets the
  /// export run to [until]. The download streams to a temp file, which takes
  /// real I/O, so the tap happens outside the fake clock.
  Future<T?> runExport<T>(
    WidgetTester tester,
    Future<T> Function() until, {
    Size size = const Size(1280, 800),
  }) async {
    final phone = size.width < 600;
    final exportButton = ValueKey(
      phone ? 'spreadsheet_editor_export_xlsx' : 'data_sheet_export_xlsx',
    );
    if (phone) {
      await tester.tap(find.byKey(const ValueKey('spreadsheet_editor_more')));
    } else {
      await tester.ensureVisible(find.byKey(exportButton));
    }
    await tester.pumpAndSettle();
    final result = await tester.runAsync(() async {
      // The save before an export uploads through a client of its own.
      await http.runWithClient(() async {
        await tester.tap(find.byKey(exportButton));
        // A menu entry acts after the next frame.
        if (phone) await tester.pump();
      }, () => client);
      return until().timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    return result;
  }

  for (final (label, size) in const [
    ('narrow', Size(360, 640)),
    ('wide', Size(1280, 800)),
  ]) {
    testWidgets('saves the workbook under the sheet name ($label)', (
      tester,
    ) async {
      await pumpEditor(tester, size: size);

      final (name, bytes) = (await runExport(
        tester,
        picker.saved,
        size: size,
      ))!;

      expect(name, 'budget.xlsx');
      expect(bytes, [1, 2, 3]);
      // A clean sheet is exported as it is, with no save first.
      expect(requests, [
        'GET $apiBasePath/files/download',
        'GET $apiBasePath/files/export/xlsx',
      ]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('saves unsaved edits before exporting', (tester) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const ValueKey('sheet_tab_add')));
    await tester.pumpAndSettle();

    await runExport(tester, picker.saved);

    final upload = requests.indexWhere((r) => r.startsWith('POST'));
    final export = requests.indexOf('GET $apiBasePath/files/export/xlsx');
    expect(upload, isNonNegative, reason: '$requests');
    expect(upload, lessThan(export), reason: '$requests');
    // The save went out ahead of the autosave, which is left with nothing.
    await tester.pump(const Duration(seconds: 3));
    expect(requests.where((r) => r.startsWith('POST')), hasLength(1));
  });

  testWidgets('says so when the export fails', (tester) async {
    exportResponse = () => http.Response('{"error":"boom"}', 500);
    await pumpEditor(tester);

    await runExport(
      tester,
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );

    expect(
      find.text(Errors.message(ApiException(500, ''), 'export the sheet')),
      findsOneWidget,
    );
    // The dialog was answered before the export failed, so the empty file
    // it left at the chosen path is cleaned up rather than kept.
    expect(saveDir.listSync(), isEmpty);
  });
}

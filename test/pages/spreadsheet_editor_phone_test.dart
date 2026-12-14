import 'dart:convert';

import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart' show DataCell;
import 'package:material_ui/material_ui.dart' hide DataCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/pages/spreadsheet_editor_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart';

/// #4229: the spreadsheet editor on a phone. The title drops the extension
/// and says which sheet is showing and whether it is saved, the bar holds
/// Undo and More, rows are tall enough to read, the formula bar shows the
/// selected cell, and the toolbar waits for a cell to be selected. The wide
/// layout keeps its Save chip and toolbars.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  /// Every upload the editor made.
  late List<String> uploads;

  setUp(() async {
    uploads = [];
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.addHost(
      HostEntry(name: 'Test', hostAddress: 'http://localhost:8080'),
    );
    await AppSettings.instance.setSessionToken('a-token');
  });

  tearDown(() async {
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    resetSharedHttpClient();
    await AppSettings.instance.setSessionToken(null);
  });

  Future<void> pumpEditor(WidgetTester tester, Size size) async {
    final sheet = jsonEncode({
      'tabs': [
        {
          'name': 'Sheet 1',
          'data': {
            'rows': [
              ['Item', 'Cost'],
              ['Rent', '1200'],
            ],
          },
          // Saved on a wide screen with short rows.
          'rowHeights': [24, 24],
        },
      ],
    });
    MockClient client() => MockClient((request) async {
      if (request.url.path.endsWith('/download')) {
        return http.Response(sheet, 200);
      }
      uploads.add('${request.method} ${request.url.path}');
      return http.Response('{}', 200);
    });
    sharedHttpClientFactory = client;
    resetSharedHttpClient();
    setViewport(tester, size);
    await http.runWithClient(() async {
      await tester.pumpWidget(
        const MaterialApp(
          home: SpreadsheetEditorPage(filePath: 'money/Budget 2026.qsheet'),
        ),
      );
      await tester.pumpAndSettle();
    }, client);
  }

  DataSheetController sheetController(WidgetTester tester) =>
      tester.widget<DataSheet>(find.byType(DataSheet)).controller!;

  Finder key(String value) => find.byKey(ValueKey(value));

  testWidgets('the title has no extension and says the sheet is saved', (
    tester,
  ) async {
    await pumpEditor(tester, narrowViewport);

    expect(find.text('Budget 2026'), findsOneWidget);
    expect(find.text('Budget 2026.qsheet'), findsNothing);
    expect(find.text('Sheet 1 · Saved'), findsOneWidget);

    sheetController(tester).updateCell(0, 0, DataCell('Thing'));
    await tester.pump();
    expect(find.text('Sheet 1 · Unsaved changes'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('the bar holds Undo and More, and Save is in More', (
    tester,
  ) async {
    await pumpEditor(tester, narrowViewport);

    expect(key('spreadsheet_editor_undo'), findsOneWidget);
    expect(key('spreadsheet_editor_more'), findsOneWidget);
    expect(key('spreadsheet_editor_save'), findsNothing);
    expect(find.byTooltip('Undo'), findsOneWidget);

    final controller = sheetController(tester);
    controller.insertRowAt(0);
    await tester.pump();
    expect(controller.rowCount, 3);
    await tester.tap(key('spreadsheet_editor_undo'));
    await tester.pump();
    expect(controller.rowCount, 2);

    await tester.tap(key('spreadsheet_editor_more'));
    await tester.pumpAndSettle();
    expect(find.text('Redo'), findsOneWidget);
    expect(find.text('Export Excel workbook'), findsOneWidget);
    await tester.tap(key('spreadsheet_editor_save'));
    await tester.pumpAndSettle();

    expect(uploads, hasLength(1));
    expect(find.text('Saved'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('rows are at least 40 tall', (tester) async {
    await pumpEditor(tester, narrowViewport);

    for (final cell in ['r0c0', 'r1c1']) {
      expect(tester.getSize(key(cell)).height, greaterThanOrEqualTo(40));
    }
    expect(tester.widget<Text>(find.text('1200')).style?.fontSize, 15);
    expect(tester.widget<Text>(find.text('1200')).textAlign, TextAlign.right);
  });

  testWidgets('the formula bar shows the selected cell', (tester) async {
    await pumpEditor(tester, narrowViewport);

    await tester.tap(key('r1c1'));
    await tester.pump();

    expect(tester.widget<Text>(key('data_sheet_name_box')).data, 'B2');
    final field = tester.widget<TextField>(key('data_sheet_formula_field'));
    expect(field.controller!.text, '1200');
    expect(
      tester.getSize(find.byType(DataSheetFormulaBar)).height,
      greaterThanOrEqualTo(48),
    );
    // The formula bar sits right under the app bar.
    expect(
      tester.getTopLeft(find.byType(DataSheetFormulaBar)).dy,
      tester.getBottomLeft(find.byType(AppBar)).dy,
    );
  });

  testWidgets('the toolbar shows only while a cell is selected', (
    tester,
  ) async {
    await pumpEditor(tester, narrowViewport);

    expect(find.byType(DataSheetFormatBar), findsNothing);
    expect(find.byType(DataSheetControlBar), findsNothing);

    await tester.tap(key('r0c0'));
    await tester.pump();

    expect(find.byType(DataSheetFormatBar), findsOneWidget);
    expect(find.byType(DataSheetControlBar), findsOneWidget);
    // One row: the formatting tools and the controls side by side.
    expect(
      tester.getCenter(find.byType(DataSheetFormatBar)).dy,
      tester.getCenter(find.byType(DataSheetControlBar)).dy,
    );
    // The format bar is laid out in full, not folded into a menu.
    expect(key('format_menu'), findsNothing);
    // Export lives in the More menu instead.
    expect(key('data_sheet_export_xlsx'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the wide layout keeps its Save chip and toolbars', (
    tester,
  ) async {
    await pumpEditor(tester, wideViewport);

    expect(find.text('Budget 2026'), findsOneWidget);
    expect(find.textContaining('Sheet 1 ·'), findsNothing);
    expect(key('spreadsheet_editor_save'), findsOneWidget);
    expect(key('spreadsheet_editor_undo'), findsNothing);
    expect(key('spreadsheet_editor_more'), findsNothing);
    expect(find.byType(DataSheetFormatBar), findsOneWidget);
    expect(key('data_sheet_export_xlsx'), findsOneWidget);
    expect(tester.getSize(key('r0c0')).height, 24);
  });
}

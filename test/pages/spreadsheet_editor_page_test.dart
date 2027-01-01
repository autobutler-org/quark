import 'dart:convert';
import 'dart:io';

import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart' show CellFormat, DataCell;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart' hide DataCell;
import 'package:quark/models/copy_format.dart';
import 'package:quark/pages/spreadsheet_editor_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/sheet_config.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';
import '../support/fake_file_picker_platform.dart';
import '../support/fake_quark_http.dart';
import '../support/pump.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  // #2779: an empty sheet opens as a blank grid rather than a single cell, and
  // a sheet that already has data keeps the size it was saved with.
  group('blank grid', () {
    setUp(() async {
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        sessionToken: 'a-token',
      );
      addTearDown(() => AppSettings.instance.setSessionToken(null));
    });

    /// Opens the editor on a file whose saved bytes are [sheet].
    Future<void> pumpEditor(WidgetTester tester, String sheet) {
      answerWith((request) {
        if (request.url.path.endsWith('/download')) {
          return http.Response(sheet, 200);
        }
        if (request.method == 'GET') return http.Response('[]', 200);
        return http.Response('{}', 200);
      });
      return pumpApp(
        tester,
        const SpreadsheetEditorPage(filePath: 'budget.qsheet'),
        size: const Size(1280, 800),
        brightness: Brightness.light,
        settle: true,
      );
    }

    DataSheetController shownSheet(WidgetTester tester) =>
        tester.widget<DataSheet>(find.byType(DataSheet)).controller!;

    void expectBlankGrid(WidgetTester tester) {
      expect(shownSheet(tester).rowCount, SheetConfig.startingRows);
      expect(shownSheet(tester).colCount, SheetConfig.startingColumns);
    }

    testWidgets('a new spreadsheet opens with a blank grid', (tester) async {
      // The bytes the Sheets page uploads for a new spreadsheet.
      await pumpEditor(
        tester,
        '{"tabs":[{"name":"Sheet 1","data":{"columns":[],"rows":[]}}]}',
      );

      expectBlankGrid(tester);
    });

    testWidgets('an empty file opens with a blank grid', (tester) async {
      await pumpEditor(tester, '');

      expectBlankGrid(tester);
    });

    testWidgets('an added tab opens with a blank grid', (tester) async {
      await pumpEditor(tester, '');

      await tester.tap(find.byKey(const ValueKey('sheet_tab_add')));
      await tester.pumpAndSettle();

      expectBlankGrid(tester);
      // Let the autosave the new tab scheduled go out.
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('a sheet with data keeps its size', (tester) async {
      await pumpEditor(
        tester,
        jsonEncode({
          'tabs': [
            {
              'name': 'Sheet 1',
              'data': {
                'rows': [
                  ['a', 'b', 'c'],
                  ['d', 'e', 'f'],
                ],
              },
            },
          ],
        }),
      );

      expect(shownSheet(tester).rowCount, 2);
      expect(shownSheet(tester).colCount, 3);
    });
  });

  // #2696: the control bar exports every tab of the spreadsheet as one Excel
  // workbook, built by the Quark from the saved sheet and handed to the save
  // dialog.
  group('export', () {
    /// Every request the editor made, as `METHOD path`, in order.
    late List<String> sentPaths;

    /// What the export answers with.
    late http.Response Function() exportResponse;

    /// Every CSV export asked for.
    late List<Uri> csvRequests;

    /// Answers every request, including the uploads that build their own
    /// client.
    late http.Client client;

    /// The desktop save dialog, and the folder its saves land in.
    late FakeFilePickerPlatform picker;
    late FilePickerPlatform previousPicker;
    late Directory saveDir;

    setUp(() async {
      saveDir = Directory.systemTemp.createTempSync('export_save');
      previousPicker = FilePickerPlatform.instance;
      picker = FakeFilePickerPlatform(saveDir);
      FilePickerPlatform.instance = picker;

      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        sessionToken: 'a-token',
      );
      addTearDown(() => AppSettings.instance.setSessionToken(null));

      sentPaths = [];
      csvRequests = [];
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
        sentPaths.add('${request.method} ${request.url.path}');
        if (request.url.path.endsWith('/export/csv')) {
          csvRequests.add(request.url);
          return http.Response.bytes(utf8.encode('a\r\n'), 200);
        }
        if (request.url.path.endsWith('/export/xlsx')) {
          expect(
            request.url.queryParameters['filePath'],
            'money/budget.qsheet',
          );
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

    tearDown(() {
      FilePickerPlatform.instance = previousPicker;
      saveDir.deleteSync(recursive: true);
    });

    Future<void> pumpEditor(
      WidgetTester tester, {
      Size size = const Size(1280, 800),
    }) => pumpApp(
      tester,
      const SpreadsheetEditorPage(filePath: 'money/budget.qsheet'),
      size: size,
      brightness: Brightness.light,
      settle: true,
    );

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
        phone ? 'spreadsheet_editor_download' : 'data_sheet_download_default',
      );
      if (phone) {
        await tester.tap(find.byKey(const ValueKey('spreadsheet_editor_more')));
      } else {
        // The control bar's Download opens a menu naming the format (#6095).
        const menu = ValueKey('data_sheet_download');
        await tester.ensureVisible(find.byKey(menu));
        await tester.tap(find.byKey(menu));
      }
      await tester.pumpAndSettle();
      final result = await tester.runAsync(() async {
        // The save before an export uploads through a client of its own.
        await http.runWithClient(() async {
          await tester.tap(find.byKey(exportButton));
          // A menu entry acts after the next frame.
          await tester.pump();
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
        expect(sentPaths, [
          'GET $apiBasePath/files/download',
          'GET $apiBasePath/files/export/xlsx',
        ]);
        expect(tester.takeException(), isNull);
      });
    }

    for (final (label, size) in const [
      ('narrow', Size(360, 640)),
      ('wide', Size(1280, 800)),
    ]) {
      testWidgets('Download names the format, with Other formats under it '
          '(#6095, $label)', (tester) async {
        await pumpEditor(tester, size: size);
        final phone = size.width < 600;
        Future<void> openMenu() async {
          final menu = ValueKey(
            phone ? 'spreadsheet_editor_more' : 'data_sheet_download',
          );
          await tester.ensureVisible(find.byKey(menu));
          await tester.tap(find.byKey(menu));
          await tester.pumpAndSettle();
        }

        await openMenu();
        expect(find.text('Download as Excel'), findsOneWidget);
        await tester.tap(
          find.byKey(
            ValueKey(
              phone
                  ? 'spreadsheet_editor_download_formats'
                  : 'data_sheet_download_formats',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('copy_format_excel')), findsOneWidget);
        // Closing the list saves nothing.
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(sentPaths.where((p) => p.contains('/export/')), isEmpty);

        await AppSettings.instance.setDownloadFormat(
          'budget.qsheet',
          CopyFormat.quark,
        );
        await tester.pumpAndSettle();
        await openMenu();
        expect(find.text('Download as Quark file'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    // #6095: a CSV holds one tab, the one on screen.
    testWidgets('saves the open tab as CSV and names it', (tester) async {
      await AppSettings.instance.setDownloadFormat(
        'budget.qsheet',
        CopyFormat.csv,
      );
      await pumpEditor(tester);
      await tester.tap(find.byKey(const ValueKey('sheet_tab_1')));
      await tester.pumpAndSettle();

      final (name, _) = (await runExport(tester, picker.saved))!;

      expect(name, 'budget.csv');
      expect(csvRequests.single.queryParameters['tab'], '1');
      expect(
        csvRequests.single.queryParameters['filePath'],
        'money/budget.qsheet',
      );
      expect(find.text('Saved the Budget tab as CSV'), findsOneWidget);
    });

    testWidgets('saves unsaved edits before exporting', (tester) async {
      await pumpEditor(tester);
      await tester.tap(find.byKey(const ValueKey('sheet_tab_add')));
      await tester.pumpAndSettle();

      await runExport(tester, picker.saved);

      final upload = sentPaths.indexWhere((r) => r.startsWith('POST'));
      final export = sentPaths.indexOf('GET $apiBasePath/files/export/xlsx');
      expect(upload, isNonNegative, reason: '$sentPaths');
      expect(upload, lessThan(export), reason: '$sentPaths');
      // The save went out ahead of the autosave, which is left with nothing.
      await tester.pump(const Duration(seconds: 3));
      expect(sentPaths.where((r) => r.startsWith('POST')), hasLength(1));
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
  });

  // #4110: leaving a sheet inside the auto-save window dropped the edit with
  // no word. It asks now, and auto-save holds while it does.
  group('leave prompt', () {
    /// Every upload the editor sent.
    late int uploads;

    setUp(() {
      uploads = 0;
      SharedPreferences.setMockInitialValues({});
      answerWith((request) {
        if (request.method == 'POST') {
          uploads++;
          return http.Response('{"files":[]}', 200);
        }
        return http.Response('', 200);
      });
    });

    /// Opens a sheet at its own URL, so its back button is the editor's own
    /// [BackButton], and makes an edit by adding a tab.
    Future<void> pumpEditedSheet(WidgetTester tester) async {
      await pumpRouted(
        tester,
        initialLocation: '/',
        brightness: Brightness.light,
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) =>
                const SpreadsheetEditorPage(filePath: 's.qsheet'),
          ),
          GoRoute(path: '/files', builder: (_, _) => const Text('files')),
        ],
      );
      await tester.tap(find.byKey(const ValueKey('sheet_tab_add')));
      await tester.pump();
      await tester.tap(find.byType(BackButton));
      // Short of the auto-save delay: long enough for the dialog to open.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('leaving an unsaved sheet asks, and auto-save waits', (
      tester,
    ) async {
      await pumpEditedSheet(tester);
      expect(find.text('Unsaved changes'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      expect(uploads, 0);

      await tester.tap(find.text('Leave'));
      await tester.pumpAndSettle();
      expect(uploads, 0);
      expect(find.text('files'), findsOneWidget);
    });

    testWidgets('cancel stays, and auto-save resumes', (tester) async {
      await pumpEditedSheet(tester);
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(uploads, 0);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(uploads, 1);
      expect(find.text('files'), findsNothing);
    });
  });

  // #2691: column widths, row heights and frozen panes live in the `.qsheet`
  // tab beside its data, and sheets saved before them still open. #2694: so do
  // column filters. #2693: and cell formats.
  group('saved state', () {
    setUp(() async {
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        sessionToken: 'a-token',
      );
      addTearDown(() => AppSettings.instance.setSessionToken(null));
    });

    final rows = {
      'rows': [
        ['Item', 'Cost'],
        ['Rent', '1200'],
        ['Food', '400'],
      ],
    };

    Future<void> pumpEditor(
      WidgetTester tester,
      Map<String, Object> tab, {
      Size size = const Size(1280, 800),
    }) {
      final sheet = jsonEncode({
        'tabs': [tab],
      });
      answerWith((request) {
        if (request.url.path.endsWith('/download')) {
          return http.Response(sheet, 200);
        }
        return http.Response('{}', 200);
      });
      return pumpApp(
        tester,
        const SpreadsheetEditorPage(filePath: 'budget.qsheet'),
        size: size,
        brightness: Brightness.light,
        settle: true,
      );
    }

    DataSheetController sheetController(WidgetTester tester) =>
        tester.widget<DataSheet>(find.byType(DataSheet)).controller!;

    for (final (name, size) in [
      ('narrow', const Size(360, 640)),
      ('wide', const Size(1280, 800)),
    ]) {
      testWidgets('a sheet saved before sizes and freeze opens ($name)', (
        tester,
      ) async {
        await pumpEditor(tester, {'name': 'Sheet 1', 'data': rows}, size: size);

        expect(find.text('Rent'), findsOneWidget);
        final controller = sheetController(tester);
        expect(controller.columnWidths, [100.0, 100.0]);
        expect(controller.rowHeights, [40.0, 40.0, 40.0]);
        expect(controller.frozenRows, 0);
        expect(controller.hasFilters, isFalse);
        expect(controller.formats, isEmpty);
        expect(find.byKey(const ValueKey('frozen_rows_divider')), findsNothing);
      });

      testWidgets('saved cell formats are drawn ($name)', (tester) async {
        await pumpEditor(tester, {
          'name': 'Sheet 1',
          'data': rows,
          'formats': [
            {'row': 0, 'col': 0, 'bold': true},
            {'row': 1, 'col': 1, 'numberFormat': 'currency', 'decimals': 0},
          ],
        }, size: size);

        final controller = sheetController(tester);
        expect(controller.formatAt(0, 0).bold, isTrue);
        expect(find.text(r'$1,200'), findsOneWidget);
        expect(controller.cellAt(1, 1).value, '1200');
      });

      testWidgets('saved filters hide their rows ($name)', (tester) async {
        await pumpEditor(tester, {
          'name': 'Sheet 1',
          'data': rows,
          'frozenRows': 1,
          'filters': [
            {
              'column': 0,
              'hidden': ['Food'],
            },
          ],
        }, size: size);

        final controller = sheetController(tester);
        expect(
          controller.filterFor(0),
          const ColumnFilter(hiddenValues: {'Food'}),
        );
        expect(find.text('Rent'), findsOneWidget);
        expect(find.text('Food'), findsNothing);
        expect(find.byKey(const ValueKey('row_num_1')), findsOneWidget);
        expect(find.byKey(const ValueKey('row_num_2')), findsNothing);
      });

      testWidgets('saved sizes and freeze are applied ($name)', (tester) async {
        await pumpEditor(tester, {
          'name': 'Sheet 1',
          'data': rows,
          'columnWidths': [150, 90],
          'rowHeights': [30, 40, 60],
          'frozenRows': 1,
          'frozenColumns': 1,
        }, size: size);

        final controller = sheetController(tester);
        expect(controller.frozenRows, 1);
        expect(controller.frozenColumns, 1);
        // A phone draws a row no shorter than 40 (#4229); the saved height
        // is kept.
        expect(controller.rowHeights.first, 30);
        expect(
          tester.getSize(find.byKey(const ValueKey('r0c0'))),
          Size(150, size.width < 600 ? 40 : 30),
        );
        expect(
          find.byKey(const ValueKey('frozen_rows_divider')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('frozen_columns_divider')),
          findsOneWidget,
        );
      });
    }

    testWidgets('a sheet with flex-era widths of the wrong length opens', (
      tester,
    ) async {
      await pumpEditor(tester, {
        'name': 'Sheet 1',
        'data': rows,
        'columnFlex': [2, 1],
        'rowHeights': [30],
      });

      final controller = sheetController(tester);
      expect(controller.columnWidths, [200.0, 100.0]);
      expect(controller.rowHeights, [30.0, 40.0, 40.0]);
    });

    testWidgets('the saved form carries the freeze, filters and formats', (
      tester,
    ) async {
      await pumpEditor(tester, {'name': 'Sheet 1', 'data': rows});

      sheetController(tester)
        ..applyFormat(
          const CellRange(top: 0, left: 0, bottom: 0, right: 1),
          (f) => f.withBold(true).withFillColor(0x4010B981),
        )
        ..setFrozenRows(1)
        ..setColumnWidth(1, 175)
        ..setColumnFilter(
          1,
          const ColumnFilter(
            condition: FilterCondition(FilterConditionKind.lessThan, '1000'),
          ),
        );
      await tester.pump();

      // Duplicating a tab round-trips it through the form it is saved in.
      await tester.longPress(find.byKey(const ValueKey('sheet_tab_0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sheet_tab_menu_duplicate')));
      await tester.pumpAndSettle();

      final copy = sheetController(tester);
      expect(copy.frozenRows, 1);
      expect(copy.columnWidths, [100.0, 175.0]);
      expect(copy.visibleRows, [0, 2]);
      expect(
        copy.formatAt(0, 1),
        const CellFormat(bold: true, fillColor: 0x4010B981),
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });
  });

  // #4229: the spreadsheet editor on a phone.
  group('phone layout', () {
    /// Every upload the editor made.
    late List<String> uploads;

    setUp(() async {
      uploads = [];
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        sessionToken: 'a-token',
      );
      addTearDown(() => AppSettings.instance.setSessionToken(null));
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
      await http.runWithClient(
        () => pumpApp(
          tester,
          const SpreadsheetEditorPage(filePath: 'money/Budget 2026.qsheet'),
          size: size,
          brightness: Brightness.light,
          settle: true,
        ),
        client,
      );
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
      expect(find.text('Download as Excel'), findsOneWidget);
      expect(find.text('Other formats…'), findsOneWidget);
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
      expect(key('data_sheet_download'), findsNothing);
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
      expect(key('data_sheet_download'), findsOneWidget);
      expect(tester.getSize(key('r0c0')).height, 24);
    });

    testWidgets('the embedded split-view header offers Share beside Save', (
      tester,
    ) async {
      final sheet = jsonEncode({
        'tabs': [
          {
            'name': 'Sheet 1',
            'data': {
              'rows': [
                ['Item', 'Cost'],
              ],
            },
          },
        ],
      });
      answerWith((request) {
        if (request.url.path.endsWith('/download')) {
          return http.Response(sheet, 200);
        }
        return http.Response('{}', 200);
      });

      await pumpApp(
        tester,
        Scaffold(
          body: EmbeddedFilePaneScope(
            isSidebarCollapsed: false,
            onToggleSidebar: () {},
            onOpenFullPage: () {},
            child: const SpreadsheetEditorPage(
              filePath: 'money/Budget 2026.qsheet',
            ),
          ),
        ),
        size: wideViewport,
        brightness: Brightness.light,
        settle: true,
      );

      expect(key('file_share'), findsOneWidget);
      expect(key('spreadsheet_editor_save'), findsOneWidget);
      expect(
        tester.getCenter(key('file_share')).dx,
        lessThan(tester.getCenter(key('spreadsheet_editor_save')).dx),
      );
    });
  });

  // #1745: the editor manages its tabs through the strip under the grid, and
  // every change goes out through the autosave.
  group('tabs and rename', () {
    /// Makes the editor's save upload fail as a refused connection would.
    var refuseUploads = false;

    setUp(() async {
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        sessionToken: 'a-token',
      );
      addTearDown(() => AppSettings.instance.setSessionToken(null));
      final sheet = jsonEncode({
        'tabs': [
          {'name': 'Sheet 1', 'data': <String, Object>{}},
          {'name': 'Budget', 'data': <String, Object>{}},
        ],
      });
      refuseUploads = false;
      answerWith((request) {
        if (refuseUploads &&
            request.url.path.startsWith('$apiBasePath/files/upload')) {
          throw http.ClientException('refused');
        }
        // The editor downloads the sheet and, to rename it, lists its folder.
        if (request.url.path.endsWith('/download')) {
          return http.Response(sheet, 200);
        }
        if (request.method == 'GET') return http.Response('[]', 200);
        return http.Response('{}', 200);
      });
    });

    Future<void> pumpEditor(WidgetTester tester) => pumpApp(
      tester,
      const SpreadsheetEditorPage(filePath: 'budget.qsheet'),
      size: const Size(1280, 800),
      brightness: Brightness.light,
      settle: true,
    );

    /// Opens the menu on the tab at [index] and chooses [action].
    Future<void> chooseFromMenu(
      WidgetTester tester,
      int index,
      String action,
    ) async {
      await tester.longPress(find.byKey(ValueKey('sheet_tab_$index')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('sheet_tab_menu_$action')));
      await tester.pumpAndSettle();
    }

    /// The change is waiting on the autosave: the save icon shows unsaved
    /// work. The timer is then let fire so none is left pending.
    Future<void> expectPendingSave(WidgetTester tester) async {
      expect(find.byIcon(QuarkIcons.save), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    }

    testWidgets('add appends Sheet (highest N + 1) and selects it', (
      tester,
    ) async {
      await pumpEditor(tester);

      await tester.tap(find.byKey(const ValueKey('sheet_tab_add')));
      await tester.pumpAndSettle();

      expect(find.text('Sheet 2'), findsOneWidget);
      expect(
        tester.widget<SheetTabStrip>(find.byType(SheetTabStrip)).selectedIndex,
        2,
      );
      await expectPendingSave(tester);
    });

    testWidgets('rename refuses a name another tab has, in any case', (
      tester,
    ) async {
      await pumpEditor(tester);

      await chooseFromMenu(tester, 0, 'rename');
      final nameField = find.descendant(
        of: find.byType(QuarkNameDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(nameField, 'BUDGET');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.text(Errors.sheetNameTaken), findsOneWidget);
      expect(find.byType(QuarkNameDialog), findsOneWidget);

      await tester.enterText(nameField, 'Totals');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.byType(QuarkNameDialog), findsNothing);
      expect(find.text('Totals'), findsOneWidget);
      await expectPendingSave(tester);
    });

    testWidgets('delete asks first, then removes the tab', (tester) async {
      await pumpEditor(tester);

      await chooseFromMenu(tester, 1, 'delete');
      await tester.tap(find.byKey(const ValueKey('delete_sheet_confirm')));
      await tester.pumpAndSettle();

      expect(find.text('Budget'), findsNothing);
      expect(find.byKey(const ValueKey('sheet_tab_1')), findsNothing);
      await expectPendingSave(tester);
    });

    String location(GoRouter router) =>
        router.routeInformationProvider.value.uri.toString();

    Future<GoRouter> pumpRoutedEditor(
      WidgetTester tester, {
      String location = '/sheets/reports/budget.qsheet',
    }) => pumpRouted(
      tester,
      size: const Size(1280, 800),
      brightness: Brightness.light,
      initialLocation: location,
      routes: [
        GoRoute(
          path: '${AppRoutes.sheets}/:path(.*)',
          builder: (_, state) => SpreadsheetEditorPage(
            filePath: state.pathParameters['path'] ?? '',
            deviceSerial: state.uri.queryParameters['serial'] ?? '',
          ),
        ),
      ],
    );

    testWidgets('the title offers rename, and cancel leaves the sheet', (
      tester,
    ) async {
      final router = await pumpRoutedEditor(tester);

      expect(find.byKey(const ValueKey('sheet_rename_title')), findsOneWidget);
      expect(find.byTooltip('Rename'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('sheet_rename_title')));
      await tester.pumpAndSettle();
      expect(find.text('Rename spreadsheet'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Rename spreadsheet'), findsNothing);
      expect(location(router), AppRoutes.sheetFile('reports/budget.qsheet'));
      // The title is the name without its extension (#4229).
      expect(find.text('budget'), findsOneWidget);
    });

    testWidgets('renaming the title follows the new name', (tester) async {
      final router = await pumpRoutedEditor(tester);

      await tester.tap(find.byKey(const ValueKey('sheet_rename_title')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'forecast',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await tester.pumpAndSettle();

      expect(location(router), AppRoutes.sheetFile('reports/forecast.qsheet'));
      expect(find.text('forecast'), findsOneWidget);
      expect(find.text('budget'), findsNothing);
    });

    testWidgets('renaming keeps the page the sheet was opened from (#2403)', (
      tester,
    ) async {
      final router = await pumpRoutedEditor(
        tester,
        location: '/sheets/reports/budget.qsheet?from=/sheets',
      );

      await tester.tap(find.byKey(const ValueKey('sheet_rename_title')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'forecast',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await tester.pumpAndSettle();

      expect(location(router), '/sheets/reports/forecast.qsheet?from=/sheets');
    });

    testWidgets('a failed save does not rename', (tester) async {
      final router = await pumpRoutedEditor(tester);
      refuseUploads = true;

      tester
          .widget<DataSheet>(find.byType(DataSheet))
          .controller!
          .updateCell(0, 0, DataCell('x'));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('sheet_rename_title')));
      await tester.pumpAndSettle();

      expect(find.text('Rename spreadsheet'), findsNothing);
      expect(
        find.text(
          Errors.message(http.ClientException('refused'), 'save the sheet'),
        ),
        findsOneWidget,
      );
      expect(location(router), AppRoutes.sheetFile('reports/budget.qsheet'));
    });
  });
}

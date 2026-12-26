import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/document_properties_mixin.dart';
import 'package:quark/controllers/workbook_viewer_controller.dart';
import 'package:quark/pages/workbook_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/workbook_viewer/workbook_convert_conflict_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// The read-only workbook viewer page (#3272): rendering sheets in a read-only
/// `DataSheet`, switching tabs, "Open as Quark sheet" with its 409 conflict
/// flow, embedded split-pane handoff, and error / disconnected states at phone
/// and desktop viewports.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  tearDown(AppSettings.instance.clearApps);

  final sampleBytes = Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'tabs': [
          {
            'name': 'Budget',
            'data': {
              'rows': [
                ['Item', 'Amount'],
                ['Rent', '1200'],
              ],
            },
          },
          {
            'name': 'Notes',
            'data': {
              'rows': [
                ['Due on the 1st'],
              ],
            },
          },
        ],
      }),
    ),
  );

  final conversions = <bool>[];

  Future<GoRouter> pumpViewer(
    WidgetTester tester, {
    LoadWorkbookPreviewFn? loadWorkbook,
    ConvertWorkbookFn? convertWorkbook,
    LoadDocumentPropertiesFn? readProperties,
    Size size = const Size(1280, 800),
    String filePath = 'finances/budget.xlsx',
  }) async {
    setViewport(tester, size);
    conversions.clear();
    final controller = WorkbookViewerController(
      path: filePath,
      loadWorkbook: loadWorkbook ?? (path, {serial}) async => sampleBytes,
      convertWorkbook:
          convertWorkbook ??
          (path, {serial, overwrite = false}) async {
            conversions.add(overwrite);
            return 'finances/budget.qsheet';
          },
      readProperties:
          readProperties ??
          (path, {serial}) async => const DocumentProperties(
            title: '2026 Budget',
            author: 'Ada Lovelace',
            sheets: 7,
            application: 'Microsoft Excel',
            countsSource: 'saved',
          ),
    );
    addTearDown(controller.dispose);
    Widget stub(String name, GoRouterState state) =>
        Scaffold(body: Text('$name:${state.pathParameters['path']}'));
    final router = GoRouter(
      initialLocation: AppRoutes.workbookViewerPath(filePath),
      routes: [
        for (final (name, prefix) in [
          ('folder', AppRoutes.files),
          ('editor', AppRoutes.sheets),
        ])
          GoRoute(
            path: '$prefix/:path(.*)',
            builder: (_, state) => stub(name, state),
          ),
        GoRoute(
          path: '${AppRoutes.workbookViewer}/:path(.*)',
          builder: (_, state) => WorkbookViewerPage(
            filePath: state.pathParameters['path'] ?? '',
            controller: controller,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  String location(GoRouter router) =>
      router.routeInformationProvider.value.uri.toString();

  final openAsSheet = find.byKey(
    const ValueKey('workbook_viewer_open_as_sheet'),
  );

  for (final (label, size) in [
    ('a phone', const Size(360, 640)),
    ('a desktop', const Size(1280, 800)),
  ]) {
    testWidgets('shows sheets read-only and switches tabs on $label', (
      tester,
    ) async {
      await pumpViewer(tester, size: size);

      expect(find.text('budget.xlsx'), findsOneWidget);
      expect(find.text('Rent'), findsOneWidget);
      expect(find.text('1200'), findsOneWidget);
      expect(find.text('Budget'), findsOneWidget);
      expect(find.text('Notes'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('workbook_viewer_download')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('sheet_tab_add')), findsNothing);

      // Cells are read-only: tapping twice and typing leaves Rent unchanged.
      await tester.tap(find.byKey(const ValueKey('r1c0')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('r1c0')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('r1c0')),
          matching: find.text('Rent'),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('data_sheet_formula_field')),
            )
            .readOnly,
        isTrue,
      );

      // Switch to the second sheet tab.
      await tester.tap(find.byKey(const ValueKey('sheet_tab_1')));
      await tester.pumpAndSettle();
      expect(find.text('Due on the 1st'), findsOneWidget);
      expect(find.text('Rent'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('offers Properties only for a format that has them', (
    tester,
  ) async {
    const properties = ValueKey('workbook_viewer_properties');
    await pumpViewer(tester, filePath: 'finances/calc.ods');
    expect(find.byKey(properties), findsOneWidget);

    // The Quark reads no metadata from the legacy binary format.
    await pumpViewer(tester, filePath: 'finances/legacy.xls');
    expect(find.text('legacy.xls'), findsOneWidget);
    expect(find.byKey(properties), findsNothing);
  });

  testWidgets('hides Open as Quark sheet without the Sheets grant', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files]);
    await pumpViewer(tester);

    expect(openAsSheet, findsNothing);
    expect(
      find.byKey(const ValueKey('workbook_viewer_download')),
      findsOneWidget,
    );
  });

  testWidgets('Open as Quark sheet converts and opens the new .qsheet', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files, AppId.sheets]);
    final router = await pumpViewer(tester);

    expect(openAsSheet, findsOneWidget);
    await tester.tap(openAsSheet);
    await tester.pumpAndSettle();

    expect(conversions, [false]);
    expect(find.text('editor:finances/budget.qsheet'), findsOneWidget);
    expect(location(router), contains('/sheets/finances/budget.qsheet'));
  });

  testWidgets('409 conflict lets the user cancel, open existing, or replace', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files, AppId.sheets]);
    final router = await pumpViewer(
      tester,
      convertWorkbook: (path, {serial, overwrite = false}) async {
        conversions.add(overwrite);
        if (!overwrite) throw const ApiException(409, 'exists');
        return 'finances/budget.qsheet';
      },
    );

    // 1. Cancel leaves the viewer open.
    await tester.tap(openAsSheet);
    await tester.pumpAndSettle();
    expect(find.byType(WorkbookConvertConflictDialog), findsOneWidget);
    expect(find.text('Spreadsheet already exists'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('workbook_convert_cancel')));
    await tester.pumpAndSettle();
    expect(conversions, [false]);
    expect(find.text('Rent'), findsOneWidget);

    // 2. Replace retries with overwrite: true and opens the new .qsheet.
    await tester.tap(openAsSheet);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workbook_convert_replace')));
    await tester.pumpAndSettle();
    expect(conversions, [false, false, true]);
    expect(find.text('editor:finances/budget.qsheet'), findsOneWidget);
    expect(location(router), contains('/sheets/finances/budget.qsheet'));
  });

  testWidgets('409 conflict Open existing opens sibling .qsheet directly', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files, AppId.sheets]);
    final router = await pumpViewer(
      tester,
      convertWorkbook: (path, {serial, overwrite = false}) async {
        conversions.add(overwrite);
        throw const ApiException(409, 'exists');
      },
    );

    await tester.tap(openAsSheet);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('workbook_convert_open_existing')),
    );
    await tester.pumpAndSettle();

    expect(conversions, [false]);
    expect(find.text('editor:finances/budget.qsheet'), findsOneWidget);
    expect(location(router), contains('/sheets/finances/budget.qsheet'));
  });

  testWidgets(
    'selects converted .qsheet in EmbeddedFilePaneScope when embedded',
    (tester) async {
      setViewport(tester, const Size(1280, 800));
      AppSettings.instance.setApps([AppId.files, AppId.sheets]);
      final selected = <(String, String)>[];
      final controller = WorkbookViewerController(
        path: 'finances/budget.xlsx',
        serial: 'usb-1',
        loadWorkbook: (path, {serial}) async => sampleBytes,
        convertWorkbook: (path, {serial, overwrite = false}) async =>
            'finances/budget.qsheet',
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          home: Scaffold(
            body: EmbeddedFilePaneScope(
              isSidebarCollapsed: false,
              onToggleSidebar: () {},
              onOpenFullPage: () {},
              onSelectFilePath: (path, serial) => selected.add((path, serial)),
              child: WorkbookViewerPage(
                filePath: 'finances/budget.xlsx',
                deviceSerial: 'usb-1',
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(openAsSheet);
      await tester.pumpAndSettle();

      expect(selected, [('finances/budget.qsheet', 'usb-1')]);
    },
  );

  testWidgets('shows disconnected view when Quark is unreachable', (
    tester,
  ) async {
    await pumpViewer(
      tester,
      loadWorkbook: (path, {serial}) async =>
          throw http.ClientException('Connection refused'),
    );

    expect(find.byType(QuarkDisconnectedView), findsOneWidget);
  });

  testWidgets('shows plain error copy and retries on load failure', (
    tester,
  ) async {
    var attempts = 0;
    await pumpViewer(
      tester,
      loadWorkbook: (path, {serial}) async {
        attempts++;
        if (attempts == 1) throw const FormatException('truncated');
        return sampleBytes;
      },
    );

    expect(find.text("Couldn't open this spreadsheet"), findsOneWidget);
    expect(
      find.text(
        Errors.message(const FormatException(), 'open the spreadsheet'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('workbook_view_retry')));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('Rent'), findsOneWidget);
  });

  group('Properties sheet (#3275)', () {
    final propertiesButton = find.byKey(
      const ValueKey('workbook_viewer_properties'),
    );

    testWidgets('shows loading then merges parsed sheet count over saved', (
      tester,
    ) async {
      final pending = Completer<DocumentProperties>();
      await pumpViewer(
        tester,
        readProperties: (path, {serial}) => pending.future,
      );

      expect(propertiesButton, findsOneWidget);
      expect(
        tester.widget<QuarkBarIconButton>(propertiesButton).tooltip,
        'Properties',
      );

      await tester.tap(propertiesButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(QuarkDocumentProperties), findsOneWidget);
      expect(find.byType(QuarkLoader), findsOneWidget);

      pending.complete(
        const DocumentProperties(
          title: '2026 Budget',
          author: 'Ada Lovelace',
          sheets: 7,
          application: 'Microsoft Excel',
          countsSource: 'saved',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2026 Budget'), findsOneWidget);
      expect(find.text('Ada Lovelace'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('document_property_sheets')),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
      expect(find.text('7'), findsNothing);
      expect(find.text('Counts from this preview.'), findsOneWidget);
    });

    testWidgets('shows plain error copy and retries on failure', (
      tester,
    ) async {
      var attempts = 0;
      await pumpViewer(
        tester,
        readProperties: (path, {serial}) async {
          attempts++;
          if (attempts == 1) {
            throw Exception('GET /previews/properties: boom');
          }
          return const DocumentProperties(
            author: 'Ada Lovelace',
            countsSource: 'saved',
          );
        },
      );

      await tester.tap(propertiesButton);
      await tester.pumpAndSettle();

      expect(
        find.text(Errors.message(Exception('boom'), 'load the properties')),
        findsOneWidget,
      );
      expect(find.textContaining('boom'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('document_properties_retry')));
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(find.text('Ada Lovelace'), findsOneWidget);
    });
  });
}

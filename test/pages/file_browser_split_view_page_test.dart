import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/pages/code_viewer_page.dart';
import 'package:quark/pages/file_browser_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_tree/file_browser_split_view.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_io_http.dart';
import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart';

/// Page-level integration tests for [FileBrowserPage] Tree split view (#3242):
/// wide-screen Tree toggle + lazy folder loading + embedded preview + Open in
/// full page navigation, medium-wide Views menu entry, narrow-screen exclusion,
/// and live viewport resize fallback/restore.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  late FakeIoQuark quark;

  FakeIoQuark buildQuark() => FakeIoQuark((method, url) async {
    if (url.path.endsWith('$apiBasePath/files/stat')) {
      final path = url.queryParameters['filePath'] ?? '';
      final isFile = path.endsWith('.txt');
      return (
        status: 200,
        body: jsonEncode({
          'isDir': !isFile,
          'fileType': isFile ? 'txt' : 'folder',
          'name': path.split('/').last,
        }),
      );
    }
    if (url.path.endsWith('$apiBasePath/files')) {
      final rootDir = url.queryParameters['rootDir'] ?? '';
      if (rootDir == 'work') {
        return (
          status: 200,
          body: jsonEncode([
            {
              'name': 'report.txt',
              'size': 21,
              'isDir': false,
              'dirPath': 'work/report.txt',
              'fileType': 'txt',
            },
          ]),
        );
      }
      return (
        status: 200,
        body: jsonEncode([
          {
            'name': 'work',
            'size': 0,
            'isDir': true,
            'dirPath': 'work/',
            'fileType': 'folder',
          },
          {
            'name': 'top.txt',
            'size': 12,
            'isDir': false,
            'dirPath': 'top.txt',
            'fileType': 'txt',
          },
        ]),
      );
    }
    if (url.path.endsWith('$apiBasePath/files/download')) {
      final path = url.queryParameters['filePath'] ?? '';
      if (path == 'work/report.txt') {
        return (status: 200, body: 'Report body contents\n');
      }
      return (status: 200, body: 'Top file\n');
    }
    return (status: 200, body: '[]');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.addHost(
      HostEntry(name: 'Test', hostAddress: 'http://localhost:8080'),
    );
    AppSettings.instance.setApps(AppId.all);
    quark = buildQuark();
  });

  tearDown(() {
    resetSharedHttpClient();
    AppSettings.instance.clearApps();
  });

  Future<GoRouter> pumpRoutedFiles(WidgetTester tester, Size size) async {
    setViewport(tester, size);
    final router = GoRouter(
      initialLocation: AppRoutes.files,
      routes: [
        GoRoute(
          path: '${AppRoutes.codeViewer}/:path(.*)',
          builder: (_, state) =>
              CodeViewerPage(filePath: state.pathParameters['path'] ?? ''),
        ),
        GoRoute(
          path: AppRoutes.files,
          builder: (_, _) => const FileBrowserPage(),
          routes: [
            GoRoute(
              path: ':path(.*)',
              builder: (_, state) => FileBrowserPage(
                initialPath: state.pathParameters['path'],
                deviceSerial: state.uri.queryParameters['serial'] ?? '',
              ),
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  Future<void> runZoned(Future<void> Function() body) =>
      HttpOverrides.runZoned(() async {
        resetSharedHttpClient();
        await body();
      }, createHttpClient: quark.createHttpClient);

  Future<void> unmount(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets(
    'wide: Tree toggle switches into split view, lazily loads folders, previews, and opens full page',
    (tester) async {
      await runZoned(() async {
        final router = await pumpRoutedFiles(tester, wideViewport);

        expect(find.byType(FileBrowserSplitView), findsNothing);
        final treeButton = find.byKey(const ValueKey('file_top_bar_tree_view'));
        expect(treeButton, findsOneWidget);

        await tester.tap(treeButton);
        await tester.pumpAndSettle();

        expect(
          AppSettings.instance.fileBrowserViewMode.value,
          FileBrowserViewMode.tree,
        );
        expect(find.byType(FileBrowserSplitView), findsOneWidget);
        expect(find.text('Select a file to preview'), findsOneWidget);

        // Expanding `work` lazily requests `/api/v1/files?rootDir=work`.
        await tester.tap(find.byKey(const ValueKey('file_tree_row_:work')));
        await tester.pumpAndSettle();
        expect(
          quark.requested.where(
            (u) =>
                u.path.endsWith('$apiBasePath/files') &&
                u.queryParameters['rootDir'] == 'work',
          ),
          isNotEmpty,
        );

        // Select `work/report.txt` and preview it in the right pane.
        await tester.tap(
          find.byKey(const ValueKey('file_tree_row_:work/report.txt')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(CodeViewerPage), findsOneWidget);
        expect(find.textContaining('Report body contents'), findsOneWidget);

        // Open in full page routes to `/code/work/report.txt`.
        await tester.tap(
          find.byKey(const ValueKey('embedded_viewer_open_full')),
        );
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/code/work/report.txt');

        // Navigating back to `/files` and clicking Tree again returns to List.
        router.go(AppRoutes.files);
        await tester.pumpAndSettle();
        expect(find.byType(FileBrowserSplitView), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('file_top_bar_tree_view')));
        await tester.pumpAndSettle();
        expect(
          AppSettings.instance.fileBrowserViewMode.value,
          FileBrowserViewMode.list,
        );
        expect(find.byType(FileBrowserSplitView), findsNothing);
        expect(find.byType(FileBrowserView), findsOneWidget);

        await unmount(tester);
      });
    },
  );

  testWidgets('medium-wide (1000x800): Views menu also offers Tree mode', (
    tester,
  ) async {
    await runZoned(() async {
      await pumpRoutedFiles(tester, const Size(1000, 800));

      expect(
        find.byKey(const ValueKey('file_top_bar_tree_view')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
      await tester.pumpAndSettle();

      final menuTree = find.byKey(const ValueKey('file_top_bar_views_tree'));
      expect(menuTree, findsOneWidget);

      await tester.tap(menuTree);
      await tester.pumpAndSettle();
      expect(find.byType(FileBrowserSplitView), findsOneWidget);

      await unmount(tester);
    });
  });

  testWidgets(
    'narrow (360x640): never shows or offers Tree mode even if persisted',
    (tester) async {
      await AppSettings.instance.setFileBrowserViewMode(
        FileBrowserViewMode.tree,
      );

      await runZoned(() async {
        await pumpRoutedFiles(tester, narrowViewport);

        expect(find.byType(FileBrowserSplitView), findsNothing);
        expect(find.byType(FileBrowserView), findsOneWidget);
        expect(
          find.byKey(const ValueKey('file_top_bar_tree_view')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('file_top_bar_views_tree')),
          findsNothing,
        );

        // Compact Sort and view sheet offers List and Grid, never Tree.
        await tester.tap(
          find.descendant(
            of: find.byType(FileSortViewBar),
            matching: find.byType(ActionChip),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('file_sort_view_list')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('file_sort_view_grid')),
          findsOneWidget,
        );
        expect(find.text('Tree'), findsNothing);

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        await unmount(tester);
      });
    },
  );

  testWidgets(
    'resizing below breakpoint falls back to list cleanly and widening restores tree state',
    (tester) async {
      await AppSettings.instance.setFileBrowserViewMode(
        FileBrowserViewMode.tree,
      );

      await runZoned(() async {
        await pumpRoutedFiles(tester, wideViewport);
        expect(find.byType(FileBrowserSplitView), findsOneWidget);

        // Expand `work` and select `work/report.txt`.
        await tester.tap(find.byKey(const ValueKey('file_tree_row_:work')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('file_tree_row_:work/report.txt')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Report body contents'), findsOneWidget);

        // Narrow below 900px: gracefully falls back to FileBrowserView.
        tester.view.physicalSize = narrowViewport;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(FileBrowserSplitView), findsNothing);
        expect(find.byType(FileBrowserView), findsOneWidget);
        expect(
          find.byKey(const ValueKey('file_top_bar_tree_view')),
          findsNothing,
        );

        // Widen back: split view returns with `work` still expanded and selected file intact.
        tester.view.physicalSize = wideViewport;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(FileBrowserSplitView), findsOneWidget);
        expect(
          find.byKey(const ValueKey('file_tree_row_:work/report.txt')),
          findsOneWidget,
        );
        expect(find.textContaining('Report body contents'), findsOneWidget);

        await unmount(tester);
      });
    },
  );
}

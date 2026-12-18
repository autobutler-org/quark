import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

FileNode _node(String path, {bool isDir = false, String serial = ''}) =>
    FileNode(
      name: path.split('/').last,
      size: 0,
      isDir: isDir,
      deviceName: '',
      devicePath: '',
      deviceSerial: serial,
      dirPath: path,
    );

/// The Files menu offers "Read as a book" on `.txt` files: it opens the book
/// reader at `/read/<path>` (carrying `serial` on external drives), while
/// tapping a `.txt` file directly still opens the text/code viewer (#4911).
void main() {
  tearDown(AppSettings.instance.clearApps);

  Future<GoRouter> openMenu(
    WidgetTester tester,
    FileNode item, {
    bool inArchive = false,
  }) async {
    final controller = FileBrowserController();
    final router = GoRouter(
      initialLocation: AppRoutes.files,
      routes: [
        GoRoute(
          path: AppRoutes.files,
          builder: (_, _) => Scaffold(
            body: FileMenuButton(
              menu: FileMenu(
                item: item,
                menuActions: FileBrowserView.defaultMenuActions,
                extractingPaths: const {},
                inArchive: inArchive,
                isSearchMode: false,
                onDispatchMenuAction: (context, node, action) =>
                    controller.handleFileAction(
                      node: node,
                      action: action,
                      context: context,
                    ),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '${AppRoutes.bookReader}/:path(.*)',
          builder: (_, state) => Text('reader ${state.pathParameters['path']}'),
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
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
    return router;
  }

  for (final name in ['novel.txt', 'CLASSIC.TXT']) {
    testWidgets('opens $name in the book reader on the internal drive', (
      tester,
    ) async {
      final router = await openMenu(tester, _node('books/$name'));
      await tester.tap(find.byKey(const ValueKey('file_menu_readAsBook')));
      await tester.pumpAndSettle();

      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/read/books/$name',
      );
    });
  }

  testWidgets('carries serial query parameter on an external drive', (
    tester,
  ) async {
    final router = await openMenu(
      tester,
      _node('novels/pride.txt', serial: 'USB-1'),
    );
    await tester.tap(find.text('Read as a book'));
    await tester.pumpAndSettle();

    expect(
      router.routerDelegate.currentConfiguration.uri.toString(),
      '/read/novels/pride.txt?serial=USB-1',
    );
  });

  for (final (why, item, inArchive) in [
    ('a Markdown file', _node('docs/readme.md'), false),
    ('an EPUB book', _node('books/novel.epub'), false),
    ('a PDF file', _node('books/manual.pdf'), false),
    ('an image', _node('photos/sunset.jpg'), false),
    ('a folder ending in .txt', _node('notes.txt', isDir: true), false),
    ('a .txt inside an archive', _node('books/novel.txt'), true),
  ]) {
    testWidgets('is not offered on $why', (tester) async {
      await openMenu(tester, item, inArchive: inArchive);
      expect(find.byKey(const ValueKey('file_menu_readAsBook')), findsNothing);
      expect(find.text('Read as a book'), findsNothing);
    });
  }

  testWidgets('is hidden without books grant', (tester) async {
    AppSettings.instance.setApps([AppId.files]);
    await openMenu(tester, _node('books/novel.txt'));
    expect(find.byKey(const ValueKey('file_menu_readAsBook')), findsNothing);
  });

  testWidgets('is shown with books grant', (tester) async {
    AppSettings.instance.setApps([AppId.files, AppId.books]);
    await openMenu(tester, _node('books/novel.txt'));
    expect(find.byKey(const ValueKey('file_menu_readAsBook')), findsOneWidget);
  });

  test('tapping a .txt file directly still opens the text/code viewer', () {
    expect(
      viewerRouteFor('novels/pride.txt'),
      AppRoutes.codeViewerPath('novels/pride.txt'),
    );
    expect(
      viewerRouteFor('novels/pride.txt', serial: 'USB-1'),
      AppRoutes.codeViewerPath('novels/pride.txt', serial: 'USB-1'),
    );
  });
}

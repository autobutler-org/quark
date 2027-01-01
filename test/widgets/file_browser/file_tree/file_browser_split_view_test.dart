import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/pages/code_viewer_page.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/pages/generic_file_viewer_page.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/markdown_viewer_page.dart';
import 'package:quark/pages/photo_edit_page.dart';
import 'package:quark/pages/plaintext_editor_page.dart';
import 'package:quark/pages/slide_editor_page.dart';
import 'package:quark/pages/spreadsheet_editor_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/slides_service.dart';
import 'package:quark/widgets/file_browser/file_tree/file_browser_split_view.dart';
import 'package:quark/widgets/slides/slide_editor_bar_bottom.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/secure_storage.dart';
import '../../../support/tap_target_guidelines.dart';
import '../../../support/test_images.dart';

FileNode _dir(String path) {
  final clean = path.replaceAll(RegExp(r'^/+|/+$'), '');
  return FileNode(
    name: clean.split('/').last,
    size: 0,
    isDir: true,
    deviceName: '',
    devicePath: '',
    deviceSerial: '',
    dirPath: '$clean/',
  );
}

FileNode _file(String path, {int size = 128, String fileType = ''}) {
  final clean = path.replaceAll(RegExp(r'^/+|/+$'), '');
  final name = clean.split('/').last;
  return FileNode(
    name: name,
    size: size,
    isDir: false,
    deviceName: '',
    devicePath: '',
    deviceSerial: '',
    dirPath: clean,
    fileType: fileType,
  );
}

/// Widget tests for [FileBrowserSplitView] and [EmbeddedFileViewer] (#3242):
/// empty preview state, lazy tree expansion, collapsible/resizable sidebar,
/// embedded viewers & editors without outer chrome, #4119 app-grant enforcement,
/// rapid-switch stale-async protection, and accessibility targets/semantics.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  late Map<String, FutureOr<http.Response> Function(http.Request)> filesByPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.addHost(
      HostEntry(name: 'Test', hostAddress: 'http://localhost:8080'),
    );
    await AppSettings.instance.setSessionToken('test-token');
    AppSettings.instance.setApps(AppId.all);

    final qdocJson = jsonEncode({
      'ops': [
        {'insert': 'Embedded doc body\n'},
      ],
    });
    final qsheetJson = jsonEncode({
      'tabs': [
        {
          'name': 'Sheet 1',
          'data': {
            'rows': [
              ['Item', 'Cost'],
              ['Rent', '1200'],
            ],
          },
        },
      ],
    });
    final qslideJson = QslideCodec.encode(
      SlidesService.newPresentation('Deck'),
    );

    filesByPath = {
      'src/app.go': (_) => http.Response('package main\nfunc main() {}\n', 200),
      'readme.md': (_) => http.Response('# Embedded Markdown\nHello\n', 200),
      'notes.qdoc': (_) => http.Response(qdocJson, 200),
      'budget.qsheet': (_) => http.Response(qsheetJson, 200),
      'deck.qslide': (_) => http.Response(qslideJson, 200),
      'book.epub': (_) => http.Response('binary', 200),
      'beach.png': (_) => http.Response.bytes(testPng64, 200),
    };

    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.url.path.endsWith('$apiBasePath/files/download')) {
        final filePath = request.url.queryParameters['filePath'] ?? '';
        final handler = filesByPath[filePath];
        if (handler != null) return handler(request);
      }
      if (request.url.path.endsWith('$apiBasePath/photos/preview') ||
          request.url.path.endsWith(
            '$apiBasePath/photos/edit/adjust/preview',
          )) {
        return http.Response.bytes(testPng64, 200);
      }
      if (request.url.path.endsWith('$apiBasePath/photos/metadata')) {
        return http.Response(
          jsonEncode({
            'fileName': 'beach.png',
            'fileSize': testPng64.length,
            'mtime': 1700000000,
            'width': 64,
            'height': 64,
            'albums': <Object>[],
          }),
          200,
        );
      }
      if (request.url.path.endsWith('$apiBasePath/files') ||
          request.url.path.endsWith('$apiBasePath/files/versions') ||
          request.url.path.endsWith('$apiBasePath/photos/tags')) {
        return http.Response('[]', 200);
      }
      if (request.url.path.endsWith('$apiBasePath/photos/edit/presets')) {
        return http.Response('{"presets":[]}', 200);
      }
      return http.Response('', 200);
    });
  });

  tearDown(() async {
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    resetSharedHttpClient();
    AppSettings.instance.clearApps();
  });

  Future<void> unmount(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Future<void> mountSplitView(
    WidgetTester tester,
    FileTreeController controller, {
    EdgeInsets padding = EdgeInsets.zero,
    Widget Function(BuildContext context, FileNode file)? viewerBuilder,
  }) async {
    setViewport(tester, wideViewport);
    var sidebarWidth = QuarkSplitView.defaultSidebarWidth;
    var collapsed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Padding(
            padding: padding,
            child: StatefulBuilder(
              builder: (context, setState) => FileBrowserSplitView(
                controller: controller,
                rootLabel: 'Files',
                sidebarWidth: sidebarWidth,
                isSidebarCollapsed: collapsed,
                onSidebarWidthChanged: (w) => setState(() => sidebarWidth = w),
                onSidebarCollapsedChanged: (c) => setState(() => collapsed = c),
                isInitialLoad: false,
                isAdmin: true,
                extractingPaths: const {},
                onToggleFolder: (dir) => controller.toggleFolder(dir),
                onSelectFile: controller.selectFile,
                onDispatchMenuAction: (_, _, _) {},
                onRetryRoot: () {},
                onOpenFullPage: (_) {},
                viewerBuilder: viewerBuilder,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'shows empty preview state, expands folders lazily, and toggles sidebar',
    (tester) async {
      final controller = FileTreeController(
        fetchFiles: (path, {serials}) async => switch (path) {
          '/work' => [_file('work/notes.txt')],
          _ => const [],
        },
      );
      addTearDown(controller.dispose);
      controller.syncRootFiles('', [_dir('work'), _file('top.txt')]);
      filesByPath['work/notes.txt'] = (_) =>
          http.Response('Work notes body\n', 200);

      await mountSplitView(tester, controller);

      expect(find.text('Select a file to preview'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('file_tree_sidebar_toggle')),
        findsOneWidget,
      );

      final handle = find.byKey(
        const ValueKey('resizable_pane_handle_files_tree'),
      );
      expect(handle, findsOneWidget);
      final semantics = tester.ensureSemantics();
      expect(tester.getSemantics(handle).label, contains('Resize file tree'));
      semantics.dispose();

      // Expand `/work` and select its child.
      await tester.tap(find.byKey(const ValueKey('file_tree_row_:work')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('file_tree_row_:work/notes.txt')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('file_tree_row_:work/notes.txt')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Work notes body'), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(BackButton), findsNothing);

      // Collapse and reopen the tree sidebar using the embedded header button.
      await tester.tap(find.byKey(const ValueKey('file_tree_sidebar_toggle')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Show file tree'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('file_tree_sidebar_toggle')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Hide file tree'), findsOneWidget);

      await unmount(tester);
    },
  );

  testWidgets(
    'embeds code/plaintext edit, markdown, generic viewer, and #4119 editor grant gating',
    (tester) async {
      final goFile = _file('src/app.go', fileType: 'go');
      final mdFile = _file('readme.md', fileType: 'md');
      final epubFile = _file('book.epub', size: 2048, fileType: 'epub');
      final docFile = _file('notes.qdoc', fileType: 'qdoc');
      final sheetFile = _file('budget.qsheet', fileType: 'qsheet');
      final slideFile = _file('deck.qslide', fileType: 'qslide');

      final controller = FileTreeController(
        fetchFiles: (_, {serials}) async => const [],
      );
      addTearDown(controller.dispose);
      controller.syncRootFiles('', [
        goFile,
        mdFile,
        epubFile,
        docFile,
        sheetFile,
        slideFile,
      ]);

      await mountSplitView(tester, controller);

      // Code viewer + inline plaintext edit + Preview toggle.
      await tester.tap(find.byKey(const ValueKey('file_tree_row_:src/app.go')));
      await tester.pumpAndSettle();
      expect(find.byType(CodeViewerPage), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(BackButton), findsNothing);

      await tester.tap(find.byKey(const ValueKey('code_viewer_edit')));
      await tester.pumpAndSettle();
      expect(find.byType(PlaintextEditorPage), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('plaintext_editor_done')));
      await tester.pumpAndSettle();
      expect(find.byType(CodeViewerPage), findsOneWidget);

      // Markdown viewer.
      await tester.tap(find.byKey(const ValueKey('file_tree_row_:readme.md')));
      await tester.pumpAndSettle();
      expect(find.byType(MarkdownViewerPage), findsOneWidget);
      expect(find.textContaining('Embedded Markdown'), findsWidgets);

      // Unsupported file -> GenericFileViewerPage with metadata and Download.
      await tester.tap(find.byKey(const ValueKey('file_tree_row_:book.epub')));
      await tester.pumpAndSettle();
      expect(find.byType(GenericFileViewerPage), findsOneWidget);
      expect(find.textContaining('2.0 KB'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      // .qdoc, .qsheet, .qslide WITHOUT grants -> fall back to GenericFileViewerPage.
      AppSettings.instance.setApps([AppId.files]);
      for (final path in ['notes.qdoc', 'budget.qsheet', 'deck.qslide']) {
        await tester.tap(find.byKey(ValueKey('file_tree_row_:$path')));
        await tester.pumpAndSettle();
        expect(
          find.byType(GenericFileViewerPage),
          findsOneWidget,
          reason: path,
        );
        expect(find.byType(DocumentEditorPage), findsNothing);
        expect(find.byType(SpreadsheetEditorPage), findsNothing);
        expect(find.byType(SlideEditorPage), findsNothing);
      }

      // Grant docs, sheets, slides -> render embedded editors without outer chrome.
      AppSettings.instance.setApps([
        AppId.files,
        AppId.docs,
        AppId.sheets,
        AppId.slides,
      ]);
      await tester.pumpAndSettle();
      // Currently selected `deck.qslide` switches straight to SlideEditorPage.
      expect(find.byType(SlideEditorPage), findsOneWidget);
      expect(find.byType(SlideEditorBarBottom), findsOneWidget);
      expect(find.byType(QuarkEditorScaffold), findsNothing);
      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(BackButton), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('file_tree_row_:budget.qsheet')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SpreadsheetEditorPage), findsOneWidget);
      expect(find.byType(SheetTabStrip), findsOneWidget);
      expect(find.text('Rent'), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      await tester.tap(find.byKey(const ValueKey('file_tree_row_:notes.qdoc')));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentEditorPage), findsOneWidget);
      expect(find.byType(QuillEditor), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      // Revoking docs grant live while previewing .qdoc immediately drops back
      // to GenericFileViewerPage (#4119).
      AppSettings.instance.setApps([AppId.files]);
      await tester.pumpAndSettle();
      expect(find.byType(DocumentEditorPage), findsNothing);
      expect(find.byType(GenericFileViewerPage), findsOneWidget);

      await unmount(tester);
    },
  );

  testWidgets(
    'rapid file switching ignores stale slow response for previous file',
    (tester) async {
      final slowFirst = Completer<void>();
      filesByPath = {
        'first.txt': (_) async {
          await slowFirst.future;
          return http.Response('FIRST_STALE_TEXT\n', 200);
        },
        'second.txt': (_) => http.Response('SECOND_FRESH_TEXT\n', 200),
      };

      final controller = FileTreeController(
        fetchFiles: (_, {serials}) async => const [],
      );
      addTearDown(controller.dispose);
      controller.syncRootFiles('', [_file('first.txt'), _file('second.txt')]);

      await mountSplitView(tester, controller);

      await tester.tap(find.byKey(const ValueKey('file_tree_row_:first.txt')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('file_tree_row_:second.txt')));
      await tester.pumpAndSettle();

      expect(find.textContaining('SECOND_FRESH_TEXT'), findsOneWidget);

      slowFirst.complete();
      await tester.pumpAndSettle();

      expect(find.textContaining('SECOND_FRESH_TEXT'), findsOneWidget);
      expect(find.textContaining('FIRST_STALE_TEXT'), findsNothing);

      await unmount(tester);
    },
  );

  testWidgets(
    'meets tap target guidelines and exposes selected/expanded semantics',
    (tester) async {
      final folderOpen = _dir('alpha');
      final folderClosed = _dir('beta');
      final childFile = _file('alpha/item.txt');
      final controller = FileTreeController(
        fetchFiles: (path, {serials}) async =>
            path == '/alpha' ? [childFile] : const [],
      );
      addTearDown(controller.dispose);
      controller.syncRootFiles('', [folderOpen, folderClosed]);
      await controller.toggleFolder(folderOpen);
      controller.selectFile(childFile);

      await mountSplitView(
        tester,
        controller,
        padding: const EdgeInsets.all(24),
        viewerBuilder: (_, file) => Center(child: Text(file.name)),
      );

      final handle = tester.ensureSemantics();
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('file_tree_row_:alpha')))
            .flagsCollection
            .isExpanded,
        Tristate.isTrue,
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('file_tree_row_:beta')))
            .flagsCollection
            .isExpanded,
        Tristate.isFalse,
      );
      expect(
        tester
            .getSemantics(
              find.byKey(const ValueKey('file_tree_row_:alpha/item.txt')),
            )
            .flagsCollection
            .isSelected,
        Tristate.isTrue,
      );
      handle.dispose();

      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('a document the app restored to a version opens afresh (#5391)', (
    tester,
  ) async {
    final docFile = _file('notes.qdoc', fileType: 'qdoc');
    final controller = FileTreeController(
      fetchFiles: (_, {serials}) async => const [],
    );
    addTearDown(controller.dispose);
    controller.syncRootFiles('', [docFile]);
    await mountSplitView(tester, controller);
    controller.selectFile(docFile);
    await tester.pumpAndSettle();

    String shown() => tester
        .widget<QuillEditor>(find.byType(QuillEditor))
        .controller
        .document
        .toPlainText();
    expect(shown(), 'Embedded doc body\n');

    filesByPath['notes.qdoc'] = (_) =>
        http.Response('{"ops":[{"insert":"An older version\\n"}]}', 200);
    controller.reloadFile(docFile);
    await tester.pumpAndSettle();
    expect(shown(), 'An older version\n');

    await unmount(tester);
  });

  testWidgets(
    'selecting a photo in split view exposes Edit and opens PhotoEditPage (#6027)',
    (tester) async {
      final photoFile = _file(
        'beach.png',
        size: testPng64.length,
        fileType: 'png',
      );
      final controller = FileTreeController(
        fetchFiles: (_, {serials}) async => [photoFile],
      );
      addTearDown(controller.dispose);
      controller.syncRootFiles('', [photoFile]);

      await mountSplitView(tester, controller);

      await tester.tap(find.byKey(const ValueKey('file_tree_row_:beach.png')));
      await tester.pumpAndSettle();

      expect(find.byType(ImageViewerPage), findsOneWidget);
      final editButton = find.byKey(const ValueKey('image_viewer_edit'));
      expect(editButton, findsOneWidget);

      await tester.tap(editButton);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pump();

      final editor = tester.widget<PhotoEditPage>(find.byType(PhotoEditPage));
      expect(editor.relPath, 'beach.png');
      expect(tester.takeException(), isNull);

      await unmount(tester);
    },
  );
}

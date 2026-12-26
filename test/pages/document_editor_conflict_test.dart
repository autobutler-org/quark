import 'dart:convert';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/document_draft.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/document_draft_store_memory.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/geist.dart';
import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #5391: a save never replaces a copy its edits did not start from. The fake
/// Quark here checks `baseSha256` as the real one does, and fails the test on
/// any write that would replace a file without one.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    mockSecureStorage();
    await loadGeist();
  });

  const host = 'http://localhost:8080';
  late DocumentDraftStore original;
  late MemoryDocumentDraftStore store;
  late Map<String, String> files;
  late List<Uri> uploads;

  /// Whether an upload lands but its answer never arrives.
  late bool loseAnswers;
  late bool readable;

  String doc(String text) => jsonEncode({
    'ops': [
      {'insert': '$text\n'},
    ],
  });

  String hash(String content) => documentSha256(utf8.encode(content));

  Future<http.Response> upload(http.Request request) async {
    uploads.add(request.url);
    final query = request.url.queryParameters;
    final folder = Uri.decodeComponent(
      request.url.path.substring('$apiBasePath/files/upload'.length),
    ).replaceAll(RegExp(r'^/+|/+$'), '');
    final name = RegExp('filename="([^"]*)"').firstMatch(request.body)![1]!;
    final content = RegExp(
      r'\r\n\r\n(.*)\r\n--',
      dotAll: true,
    ).firstMatch(request.body)![1]!;
    var path = folder.isEmpty ? name : '$folder/$name';
    if (query['overwrite'] == 'true') {
      expect(query, contains('baseSha256'), reason: 'a blind overwrite');
      final current = files[path];
      if (current == null || hash(current) != query['baseSha256']) {
        return http.Response('{"error":"changed","landed":[]}', 412);
      }
    } else if (files.containsKey(path)) {
      expect(query['keepBoth'], 'true');
      path = path.replaceFirst('.qdoc', '_(1).qdoc');
    }
    files[path] = content;
    if (loseAnswers) throw http.ClientException('connection reset');
    return http.Response(
      jsonEncode({
        'paths': [path],
      }),
      200,
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    original = documentDraftStore;
    documentDraftStore = store = MemoryDocumentDraftStore();
    await AppSettings.instance.load();
    await AppSettings.instance.addHost(
      HostEntry(name: 'Test', hostAddress: host),
    );
    await AppSettings.instance.setSessionToken('a-token');
    await AppSettings.instance.setUsername('ada');
    files = {'notes/a.qdoc': doc('hello')};
    uploads = [];
    loseAnswers = false;
    readable = true;
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.method == 'POST') return upload(request);
      if (request.url.path.endsWith('/download')) {
        if (!readable) return http.Response('', 403);
        final wanted = Uri.decodeFull('${request.url}');
        final path = files.keys.where((path) => wanted.contains(path));
        return path.isEmpty
            ? http.Response('{"error":"not found"}', 404)
            : http.Response(files[path.first]!, 200);
      }
      return http.Response('[]', 200);
    });
  });

  tearDown(() async {
    documentDraftStore = original;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    await AppSettings.instance.setUsername(null);
    await AppSettings.instance.setSessionToken(null);
  });

  Future<GoRouter> pumpEditor(
    WidgetTester tester, [
    Size size = const Size(1280, 800),
  ]) async {
    setViewport(tester, size);
    final router = GoRouter(
      initialLocation: '/docs/notes/a.qdoc',
      routes: [
        GoRoute(
          path: '${AppRoutes.docs}/:path(.*)',
          builder: (_, state) => DocumentEditorPage(
            filePath: state.pathParameters['path'] ?? '',
            startInEditMode: true,
          ),
        ),
        GoRoute(
          path: '/files/:path(.*)',
          builder: (_, _) => const Text('left'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
        routerConfig: router,
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  String location(GoRouter router) =>
      Uri.decodeFull('${router.routeInformationProvider.value.uri}');

  Document document(WidgetTester tester) =>
      tester.widget<QuillEditor>(find.byType(QuillEditor)).controller.document;

  Future<void> edit(WidgetTester tester, String text) async {
    document(tester).insert(0, text);
    await tester.pump();
  }

  Future<void> autoSave(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  }

  Future<bool> hasDraft([String path = 'notes/a.qdoc']) async =>
      await store.read(host, 'ada', path: path) != null;

  final later = find.byKey(const ValueKey('document_conflict_later'));
  final newer = find.byKey(const ValueKey('document_conflict_newer'));
  final mine = find.byKey(const ValueKey('document_conflict_mine'));

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('deciding later replaces nothing, and Save asks again at '
        '${size.width}', (tester) async {
      await pumpEditor(tester, size);
      files['notes/a.qdoc'] = doc('theirs');
      await edit(tester, 'mine ');
      await autoSave(tester);
      expect(find.text('This document changed elsewhere'), findsOneWidget);
      for (final button in [later, newer, mine]) {
        expect(button.hitTestable(), findsOneWidget);
      }
      expect(tester.takeException(), isNull);

      await tester.tap(later);
      await tester.pumpAndSettle();
      final status = find.text('Changed elsewhere');
      expect(status, findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(status).didExceedMaxLines,
        isFalse,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(await hasDraft(), isTrue);

      await edit(tester, 'more ');
      final sent = uploads.length;
      await autoSave(tester);
      expect(uploads, hasLength(sent));
      expect(later, findsNothing);

      if (size.width < 600) {
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save now'));
      } else {
        await tester.tap(find.text('Save'));
      }
      await tester.pumpAndSettle();
      expect(later, findsOneWidget);
      expect(files, {'notes/a.qdoc': doc('theirs')});
    });
  }

  testWidgets('keeping mine saves a copy and goes on in it', (tester) async {
    final router = await pumpEditor(tester);
    files['notes/a.qdoc'] = doc('theirs');
    files['notes/a (my copy).qdoc'] = doc('an older copy');
    await edit(tester, 'mine ');
    await autoSave(tester);
    await tester.tap(mine);
    await tester.pumpAndSettle();

    expect(location(router), '/docs/notes/a (my copy)_(1).qdoc');
    expect(find.text('a (my copy)_(1)'), findsOneWidget);
    expect(document(tester).toPlainText(), 'mine hello\n');
    expect(find.text('Saved'), findsOneWidget);
    expect(await hasDraft(), isFalse);

    await edit(tester, 'still ');
    await autoSave(tester);
    expect(files, {
      'notes/a.qdoc': doc('theirs'),
      'notes/a (my copy).qdoc': doc('an older copy'),
      'notes/a (my copy)_(1).qdoc': doc('still mine hello'),
    });
  });

  testWidgets('using the newer version drops the edits and their draft', (
    tester,
  ) async {
    await pumpEditor(tester);
    files['notes/a.qdoc'] = doc('theirs');
    await edit(tester, 'mine ');
    await autoSave(tester);
    await tester.tap(newer);
    await tester.pumpAndSettle();
    expect(document(tester).toPlainText(), 'theirs\n');
    expect(find.text('Saved'), findsOneWidget);
    expect(await hasDraft(), isFalse);

    await edit(tester, 'and ');
    await autoSave(tester);
    expect(files['notes/a.qdoc'], doc('and theirs'));
  });

  testWidgets('a newer version that cannot be read costs no edits', (
    tester,
  ) async {
    await pumpEditor(tester);
    files['notes/a.qdoc'] = doc('theirs');
    await edit(tester, 'mine ');
    await autoSave(tester);
    readable = false;
    await tester.tap(newer);
    await tester.pumpAndSettle();
    expect(document(tester).toPlainText(), 'mine hello\n');
    expect(find.text('Changed elsewhere'), findsOneWidget);
    expect(await hasDraft(), isTrue);
  });

  testWidgets('a newer version gone by the time it is asked for says so', (
    tester,
  ) async {
    await pumpEditor(tester);
    files['notes/a.qdoc'] = doc('theirs');
    await edit(tester, 'mine ');
    await autoSave(tester);
    files.clear();
    await tester.tap(newer);
    await tester.pumpAndSettle();
    expect(find.text('This document was deleted or moved'), findsOneWidget);
    await tester.tap(later);
    await tester.pumpAndSettle();
    expect(document(tester).toPlainText(), 'mine hello\n');
    expect(await hasDraft(), isTrue);
  });

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('a deleted document is saved as a new file at ${size.width}', (
      tester,
    ) async {
      final router = await pumpEditor(tester, size);
      files.clear();
      await edit(tester, 'mine ');
      await autoSave(tester);
      expect(find.text('This document was deleted or moved'), findsOneWidget);
      expect(newer, findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(later);
      await tester.pumpAndSettle();
      expect(find.text('Document is gone'), findsOneWidget);
      expect(files, isEmpty);

      if (size.width < 600) {
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save now'));
      } else {
        await tester.tap(find.text('Save'));
      }
      await tester.pumpAndSettle();
      await tester.tap(mine);
      await tester.pumpAndSettle();
      expect(files, {'notes/a.qdoc': doc('mine hello')});
      expect(location(router), startsWith('/docs/notes/a.qdoc'));
      expect(find.text('Saved'), findsOneWidget);
      expect(await hasDraft(), isFalse);
    });
  }

  testWidgets('a new file never replaces one that took the name', (
    tester,
  ) async {
    await pumpEditor(tester);
    files.clear();
    await edit(tester, 'mine ');
    await autoSave(tester);
    files['notes/a.qdoc'] = doc('someone else');
    await tester.tap(mine);
    await tester.pumpAndSettle();
    expect(files, {
      'notes/a.qdoc': doc('someone else'),
      'notes/a_(1).qdoc': doc('mine hello'),
    });
  });

  testWidgets('a save whose answer got lost is not a conflict', (tester) async {
    await pumpEditor(tester);
    loseAnswers = true;
    await edit(tester, 'one ');
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(files['notes/a.qdoc'], doc('one hello'));
    expect(find.text('Waiting for Quark'), findsOneWidget);

    loseAnswers = false;
    await edit(tester, 'two ');
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(later, findsNothing);
    expect(files['notes/a.qdoc'], doc('two one hello'));
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('a draft restored over a changed document asks', (tester) async {
    await store.write(
      host,
      'ada',
      DocumentDraft(
        path: 'notes/a.qdoc',
        bytes: utf8.encode(doc('mine')),
        baseSha256: hash(doc('hello')),
        writtenAt: DateTime.now(),
      ),
    );
    files['notes/a.qdoc'] = doc('theirs');
    await pumpEditor(tester);
    await tester.tap(find.byKey(const ValueKey('document_draft_restore')));
    await tester.pumpAndSettle();
    await autoSave(tester);
    expect(find.text('This document changed elsewhere'), findsOneWidget);
    expect(files['notes/a.qdoc'], doc('theirs'));
    await tester.tap(later);
    await tester.pumpAndSettle();
    expect(document(tester).toPlainText(), 'mine\n');
  });

  testWidgets('a new, empty document saves over its empty file', (
    tester,
  ) async {
    files['notes/a.qdoc'] = '';
    await pumpEditor(tester);
    await edit(tester, 'first');
    await autoSave(tester);
    expect(files['notes/a.qdoc'], doc('first'));
  });

  testWidgets('Done and rename ask, and rename does not go on', (tester) async {
    await pumpEditor(tester);
    files['notes/a.qdoc'] = doc('theirs');
    await edit(tester, 'mine ');
    await tester.tap(find.byKey(const ValueKey('document_editor_done')));
    await tester.pumpAndSettle();
    expect(later, findsOneWidget);
    await tester.tap(later);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('doc_rename_title')));
    await tester.pumpAndSettle();
    expect(later, findsOneWidget);
    expect(find.text('Rename document'), findsNothing);
    await tester.tap(later);
    await tester.pumpAndSettle();
    expect(find.text('Rename document'), findsNothing);
    expect(files, {'notes/a.qdoc': doc('theirs')});
  });

  testWidgets('the leave prompt comes first, and staying asks', (tester) async {
    await pumpEditor(tester);
    files['notes/a.qdoc'] = doc('theirs');
    await edit(tester, 'mine ');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Unsaved changes'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await autoSave(tester);
    await tester.tap(later);
    await tester.pumpAndSettle();

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect(find.text('left'), findsOneWidget);
    expect(files, {'notes/a.qdoc': doc('theirs')});
    expect(await hasDraft(), isFalse);
  });

  testWidgets('in the Files split view the copy opens in the pane', (
    tester,
  ) async {
    setViewport(tester, const Size(1280, 800));
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: Material(
          child: EmbeddedFilePaneScope(
            isSidebarCollapsed: false,
            onToggleSidebar: () {},
            onSelectFilePath: (path, serial) => opened.add(path),
            child: const DocumentEditorPage(
              filePath: '/notes/a.qdoc',
              startInEditMode: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    files['notes/a.qdoc'] = doc('theirs');
    await edit(tester, 'mine ');
    await autoSave(tester);
    await tester.tap(mine);
    await tester.pumpAndSettle();
    expect(opened, ['notes/a (my copy).qdoc']);
    expect(files['notes/a (my copy).qdoc'], doc('mine hello'));
    expect(files['notes/a.qdoc'], doc('theirs'));
    expect(await hasDraft(), isFalse);
  });
}

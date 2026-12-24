import 'dart:convert';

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
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/document_draft_store_memory.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #5390: the editor keeps unsaved edits on the device and offers them back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  const host = 'http://localhost:8080';
  late DocumentDraftStore original;
  late MemoryDocumentDraftStore store;
  late Map<String, String> files;
  late bool reachable;

  String doc(String text) => jsonEncode({
    'ops': [
      {'insert': '$text\n'},
    ],
  });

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
    files = {'a.qdoc': doc('hello'), 'b.qdoc': doc('other')};
    reachable = true;
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.url.path.endsWith('/download')) {
        return http.Response(
          files.entries
              .firstWhere((file) => '${request.url}'.contains(file.key))
              .value,
          200,
        );
      }
      if (request.method == 'POST') {
        if (!reachable) throw http.ClientException('no route');
        return http.Response('{}', 200);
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
      initialLocation: '/docs/a.qdoc',
      routes: [
        GoRoute(
          path: '${AppRoutes.docs}/:path(.*)',
          builder: (_, state) =>
              DocumentEditorPage(filePath: state.pathParameters['path'] ?? ''),
        ),
        GoRoute(path: '/files', builder: (_, _) => const Text('files')),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        key: UniqueKey(),
        theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
        routerConfig: router,
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  Document document(WidgetTester tester) =>
      tester.widget<QuillEditor>(find.byType(QuillEditor)).controller.document;

  Future<void> edit(WidgetTester tester, String text) async {
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    document(tester).insert(0, text);
    await tester.pump();
  }

  Future<DocumentDraft?> stored([String path = 'a.qdoc']) =>
      store.read(host, 'ada', path: path);

  Future<void> keep(String text, {String base = 'hello'}) => store.write(
    host,
    'ada',
    DocumentDraft(
      path: 'a.qdoc',
      bytes: utf8.encode(doc(text)),
      baseSha256: documentSha256(utf8.encode(doc(base))),
      writtenAt: DateTime.now(),
    ),
  );

  final restore = find.byKey(const ValueKey('document_draft_restore'));
  final discard = find.byKey(const ValueKey('document_draft_discard'));

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('restoring brings the edits back unsaved at ${size.width}', (
      tester,
    ) async {
      reachable = false;
      await keep('hello again');
      await pumpEditor(tester, size);
      expect(find.text('Restore unsaved edits?'), findsOneWidget);
      expect(find.textContaining('from Today at'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(restore);
      await tester.pumpAndSettle();
      expect(document(tester).toPlainText(), 'hello again\n');
      expect(find.text('Saved'), findsNothing);
      expect(await stored(), isNotNull);

      reachable = true;
      await tester.pump(const Duration(minutes: 2));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);
      expect(await stored(), isNull);
    });
  }

  testWidgets('discarding keeps the document as it is on the Quark', (
    tester,
  ) async {
    await keep('hello again');
    await pumpEditor(tester);
    await tester.tap(discard);
    await tester.pumpAndSettle();
    expect(document(tester).toPlainText(), 'hello\n');
    expect(find.text('Read-only'), findsOneWidget);
    expect(await stored(), isNull);
  });

  testWidgets('a draft that says the same is dropped without asking', (
    tester,
  ) async {
    await keep('hello');
    await pumpEditor(tester);
    expect(restore, findsNothing);
    expect(await stored(), isNull);
  });

  testWidgets('edits survive the app going to the background and closing', (
    tester,
  ) async {
    reachable = false;
    await pumpEditor(tester);
    await edit(tester, 'one ');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(await stored(), isNotNull);
    document(tester).insert(0, 'two ');
    await tester.pumpWidget(const SizedBox());

    await pumpEditor(tester);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(document(tester).toPlainText(), 'two one hello\n');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('leaving drops the draft with the edits', (tester) async {
    reachable = false;
    await pumpEditor(tester);
    await edit(tester, 'one ');
    await tester.pump(const Duration(milliseconds: 1500));
    expect(await stored(), isNotNull);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect(find.text('files'), findsOneWidget);
    expect(await stored(), isNull);
  });

  testWidgets('going to another document keeps the edits of the first', (
    tester,
  ) async {
    reachable = false;
    final router = await pumpEditor(tester);
    await edit(tester, 'one ');
    router.go('/docs/b.qdoc');
    await tester.pumpAndSettle();
    expect(document(tester).toPlainText(), 'other\n');
    expect(find.text('Read-only'), findsOneWidget);
    expect(utf8.decode((await stored())!.bytes), doc('one hello'));
    expect(await stored('b.qdoc'), isNull);
  });
}

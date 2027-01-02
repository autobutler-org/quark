import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/models/document_draft.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/document_draft_store_memory.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';
import '../support/fake_file_picker_platform.dart';
import '../support/fake_quark_http.dart';
import '../support/geist.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

String _doc(String text) => jsonEncode({
  'ops': [
    {'insert': '$text\n'},
  ],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(loadGeist);
  useFakeQuark();

  // #5391: a save never replaces a copy its edits did not start from. The fake
  // Quark here checks `baseSha256` as the real one does, and fails the test on
  // any write that would replace a file without one.
  group('conflict', () {
    const host = 'http://localhost:8080';
    late DocumentDraftStore original;
    late MemoryDocumentDraftStore store;
    late Map<String, String> files;
    late List<Uri> uploads;

    /// Whether an upload lands but its answer never arrives.
    late bool loseAnswers;
    late bool readable;
    late bool reachable;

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
      original = documentDraftStore;
      documentDraftStore = store = MemoryDocumentDraftStore();
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: host)],
        sessionToken: 'a-token',
        username: 'ada',
      );
      addTearDown(() async {
        await AppSettings.instance.setUsername(null);
        await AppSettings.instance.setSessionToken(null);
      });
      files = {'notes/a.qdoc': _doc('hello')};
      uploads = [];
      loseAnswers = false;
      readable = true;
      reachable = true;
      answerWith((request) {
        if (!reachable) throw http.ClientException('no route');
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

    tearDown(() {
      documentDraftStore = original;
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

    Document document(WidgetTester tester) => tester
        .widget<QuillEditor>(find.byType(QuillEditor))
        .controller
        .document;

    Future<void> edit(WidgetTester tester, String text) async {
      document(tester).insert(0, text);
      await tester.pump();
    }

    Future<void> autoSave(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    }

    // #5874: the Quark writes the Word file from the document it holds.
    group('Download', () {
      late List<String> downloads;

      setUp(() {
        downloads = [];
        saveDownloadedCopy =
            (
              path, {
              serial,
              required fileName,
              format,
              document,
              tab,
              onPdfChecked,
            }) async {
              downloads.add('$path > $fileName: ${files[path]}');
              return (savedAt: '/me', locationKept: false);
            };
      });
      tearDown(() => saveDownloadedCopy = FilesService.saveCopy);

      Future<void> download(WidgetTester tester) async {
        await tester.tap(find.byKey(const ValueKey('document_editor_more')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('document_more_download')));
        await tester.pumpAndSettle();
      }

      testWidgets('saves what is on screen as Word', (tester) async {
        await pumpEditor(tester);
        await edit(tester, 'oh ');
        await download(tester);
        expect(downloads, ['notes/a.qdoc > a.docx: ${_doc('oh hello')}']);
        expect(find.text('Saved as Word'), findsOneWidget);
      });

      testWidgets(
        'Other formats saves the edits first, in the one picked, and the row '
        'names it next time (#6095)',
        (tester) async {
          await pumpEditor(tester);
          await edit(tester, 'oh ');
          await tester.tap(find.byKey(const ValueKey('document_editor_more')));
          await tester.pumpAndSettle();
          expect(find.text('Download as Word'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey('document_more_download_formats')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('copy_format_text')));
          await tester.pumpAndSettle();

          expect(downloads, ['notes/a.qdoc > a.txt: ${_doc('oh hello')}']);
          expect(find.text('Saved as plain text'), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('document_editor_more')));
          await tester.pumpAndSettle();
          expect(find.text('Download as Plain text'), findsOneWidget);
        },
      );

      testWidgets('stops when the edits cannot be saved', (tester) async {
        await pumpEditor(tester);
        files['notes/a.qdoc'] = _doc('someone else');
        await edit(tester, 'oh ');
        await download(tester);
        expect(downloads, isEmpty);
        expect(find.textContaining('Saved as'), findsNothing);
      });

      testWidgets(
        'exports the open in-memory document as PDF offline without saving or '
        'fetching (#6036)',
        (tester) async {
          final saveDir = Directory.systemTemp.createTempSync('doc_pdf_save');
          final previousPicker = FilePickerPlatform.instance;
          final picker = FakeFilePickerPlatform(saveDir);
          FilePickerPlatform.instance = picker;
          addTearDown(() {
            FilePickerPlatform.instance = previousPicker;
            saveDir.deleteSync(recursive: true);
          });
          saveDownloadedCopy = FilesService.saveCopy;
          AppSettings.instance.documentAutoSave.value = false;
          addTearDown(() => AppSettings.instance.documentAutoSave.value = true);
          await AppSettings.instance.setDownloadFormat(
            'a.qdoc',
            CopyFormat.pdf,
          );

          await pumpEditor(tester);
          reachable = false;
          await edit(tester, 'offline ');
          requests.clear();

          await tester.tap(find.byKey(const ValueKey('document_editor_more')));
          await tester.pumpAndSettle();
          final (name, bytes) = (await tester.runAsync(() async {
            await tester.tap(
              find.byKey(const ValueKey('document_more_download')),
            );
            return picker.saved().timeout(const Duration(seconds: 5));
          }))!;
          await tester.pumpAndSettle();

          expect(requests, isEmpty);
          expect(name, 'a.pdf');
          expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
          expect(find.text('Saved as PDF'), findsOneWidget);
        },
      );

      testWidgets(
        'offers Change when offline with unsaved edits and exports PDF from '
        'memory (#6036)',
        (tester) async {
          final saveDir = Directory.systemTemp.createTempSync('doc_pdf_change');
          final previousPicker = FilePickerPlatform.instance;
          final picker = FakeFilePickerPlatform(saveDir);
          FilePickerPlatform.instance = picker;
          addTearDown(() {
            FilePickerPlatform.instance = previousPicker;
            saveDir.deleteSync(recursive: true);
          });
          saveDownloadedCopy = FilesService.saveCopy;

          await pumpEditor(tester);
          reachable = false;
          await edit(tester, 'offline 中文 ');
          await download(tester);

          expect(find.text('Change'), findsOneWidget);
          await tester.tap(find.text('Change'));
          await tester.pumpAndSettle();

          requests.clear();
          await tester.tap(find.byKey(const ValueKey('copy_format_pdf')));
          await tester.pumpAndSettle();
          const expectedNotice =
              'Saved as PDF, but some characters won’t show in it';
          for (
            var i = 0;
            i < 20 && find.text(expectedNotice).evaluate().isEmpty;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();
          final bytes = File('${saveDir.path}/a.pdf').readAsBytesSync();

          // The earlier Word attempt scheduled DocumentSaveController's
          // jittered background upload retry; switching to PDF itself fetches
          // and exports nothing over the network.
          expect(
            requests.where((r) => !r.url.path.contains('/files/upload')),
            isEmpty,
          );
          expect(picker.offered, ['a.pdf']);
          expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
          expect(find.text(expectedNotice), findsOneWidget);
        },
      );
    });

    Future<bool> hasDraft([String path = 'notes/a.qdoc']) async =>
        await store.read(host, 'ada', path: path) != null;

    final later = find.byKey(const ValueKey('document_conflict_later'));
    final newer = find.byKey(const ValueKey('document_conflict_newer'));
    final mine = find.byKey(const ValueKey('document_conflict_mine'));

    for (final size in [const Size(360, 640), const Size(1280, 800)]) {
      testWidgets('deciding later replaces nothing, and Save asks again at '
          '${size.width}', (tester) async {
        await pumpEditor(tester, size);
        files['notes/a.qdoc'] = _doc('theirs');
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
        expect(files, {'notes/a.qdoc': _doc('theirs')});
      });
    }

    testWidgets('keeping mine saves a copy and goes on in it', (tester) async {
      final router = await pumpEditor(tester);
      files['notes/a.qdoc'] = _doc('theirs');
      files['notes/a (my copy).qdoc'] = _doc('an older copy');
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
        'notes/a.qdoc': _doc('theirs'),
        'notes/a (my copy).qdoc': _doc('an older copy'),
        'notes/a (my copy)_(1).qdoc': _doc('still mine hello'),
      });
    });

    testWidgets('using the newer version drops the edits and their draft', (
      tester,
    ) async {
      await pumpEditor(tester);
      files['notes/a.qdoc'] = _doc('theirs');
      await edit(tester, 'mine ');
      await autoSave(tester);
      await tester.tap(newer);
      await tester.pumpAndSettle();
      expect(document(tester).toPlainText(), 'theirs\n');
      expect(find.text('Saved'), findsOneWidget);
      expect(await hasDraft(), isFalse);

      await edit(tester, 'and ');
      await autoSave(tester);
      expect(files['notes/a.qdoc'], _doc('and theirs'));
    });

    testWidgets('a newer version that cannot be read costs no edits', (
      tester,
    ) async {
      await pumpEditor(tester);
      files['notes/a.qdoc'] = _doc('theirs');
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
      files['notes/a.qdoc'] = _doc('theirs');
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
      testWidgets(
        'a deleted document is saved as a new file at ${size.width}',
        (tester) async {
          final router = await pumpEditor(tester, size);
          files.clear();
          await edit(tester, 'mine ');
          await autoSave(tester);
          expect(
            find.text('This document was deleted or moved'),
            findsOneWidget,
          );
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
          expect(files, {'notes/a.qdoc': _doc('mine hello')});
          expect(location(router), startsWith('/docs/notes/a.qdoc'));
          expect(find.text('Saved'), findsOneWidget);
          expect(await hasDraft(), isFalse);
        },
      );
    }

    testWidgets('a new file never replaces one that took the name', (
      tester,
    ) async {
      await pumpEditor(tester);
      files.clear();
      await edit(tester, 'mine ');
      await autoSave(tester);
      files['notes/a.qdoc'] = _doc('someone else');
      await tester.tap(mine);
      await tester.pumpAndSettle();
      expect(files, {
        'notes/a.qdoc': _doc('someone else'),
        'notes/a_(1).qdoc': _doc('mine hello'),
      });
    });

    testWidgets('a save whose answer got lost is not a conflict', (
      tester,
    ) async {
      await pumpEditor(tester);
      loseAnswers = true;
      await edit(tester, 'one ');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(files['notes/a.qdoc'], _doc('one hello'));
      expect(find.text('Waiting for Quark'), findsOneWidget);

      loseAnswers = false;
      await edit(tester, 'two ');
      await tester.pump(const Duration(minutes: 2));
      await tester.pumpAndSettle();
      expect(later, findsNothing);
      expect(files['notes/a.qdoc'], _doc('two one hello'));
      expect(find.text('Saved'), findsOneWidget);
    });

    testWidgets('a draft restored over a changed document asks', (
      tester,
    ) async {
      await store.write(
        host,
        'ada',
        DocumentDraft(
          path: 'notes/a.qdoc',
          bytes: utf8.encode(_doc('mine')),
          baseSha256: hash(_doc('hello')),
          writtenAt: DateTime.now(),
        ),
      );
      files['notes/a.qdoc'] = _doc('theirs');
      await pumpEditor(tester);
      await tester.tap(find.byKey(const ValueKey('document_draft_restore')));
      await tester.pumpAndSettle();
      await autoSave(tester);
      expect(find.text('This document changed elsewhere'), findsOneWidget);
      expect(files['notes/a.qdoc'], _doc('theirs'));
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
      expect(files['notes/a.qdoc'], _doc('first'));
    });

    testWidgets('Done and rename ask, and rename does not go on', (
      tester,
    ) async {
      await pumpEditor(tester);
      files['notes/a.qdoc'] = _doc('theirs');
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
      expect(files, {'notes/a.qdoc': _doc('theirs')});
    });

    testWidgets('the leave prompt comes first, and staying asks', (
      tester,
    ) async {
      await pumpEditor(tester);
      files['notes/a.qdoc'] = _doc('theirs');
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
      expect(files, {'notes/a.qdoc': _doc('theirs')});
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
      files['notes/a.qdoc'] = _doc('theirs');
      await edit(tester, 'mine ');
      await autoSave(tester);
      await tester.tap(mine);
      await tester.pumpAndSettle();
      expect(opened, ['notes/a (my copy).qdoc']);
      expect(files['notes/a (my copy).qdoc'], _doc('mine hello'));
      expect(files['notes/a.qdoc'], _doc('theirs'));
      expect(await hasDraft(), isFalse);
    });
  });

  // #5390: the editor keeps unsaved edits on the device and offers them back.
  group('draft', () {
    const host = 'http://localhost:8080';
    late DocumentDraftStore original;
    late MemoryDocumentDraftStore store;
    late Map<String, String> files;
    late bool reachable;

    setUp(() async {
      original = documentDraftStore;
      documentDraftStore = store = MemoryDocumentDraftStore();
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: host)],
        sessionToken: 'a-token',
        username: 'ada',
      );
      addTearDown(() async {
        await AppSettings.instance.setUsername(null);
        await AppSettings.instance.setSessionToken(null);
      });
      files = {'a.qdoc': _doc('hello'), 'b.qdoc': _doc('other')};
      reachable = true;
      answerWith((request) {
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

    tearDown(() {
      documentDraftStore = original;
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
            builder: (_, state) => DocumentEditorPage(
              filePath: state.pathParameters['path'] ?? '',
            ),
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

    Document document(WidgetTester tester) => tester
        .widget<QuillEditor>(find.byType(QuillEditor))
        .controller
        .document;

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
        bytes: utf8.encode(_doc(text)),
        baseSha256: documentSha256(utf8.encode(_doc(base))),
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
      expect(utf8.decode((await stored())!.bytes), _doc('one hello'));
      expect(await stored('b.qdoc'), isNull);
    });
  });

  // #4110: auto-save kept running while the editor asked "Leave without
  // saving?", so the edit the dialog asked about saved itself behind it.
  group('leave prompt', () {
    /// Every upload the editor sent.
    late int uploads;

    /// Holds an upload open until the test completes it, when set.
    Completer<void>? uploadGate;

    setUp(() {
      uploads = 0;
      uploadGate = null;
      SharedPreferences.setMockInitialValues({});
      answerWith((request) async {
        if (request.method == 'POST') {
          uploads++;
          await uploadGate?.future;
          return http.Response('{"files":[]}', 200);
        }
        return http.Response('', 200);
      });
    });

    /// Opens a new doc in edit mode at its own URL, so its back button is the
    /// editor's own [BackButton], which leaves through the prompt.
    Future<void> pumpEditor(WidgetTester tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const DocumentEditorPage(
              filePath: 'q.qdoc',
              startInEditMode: true,
            ),
          ),
          GoRoute(path: '/files', builder: (_, _) => const Text('files')),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MaterialApp.router(
          routerConfig: router,
          localizationsDelegates:
              FlutterQuillLocalizations.localizationsDelegates,
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> type(WidgetTester tester, String text) async {
      await tester.tap(find.byType(QuillEditor));
      await tester.pumpAndSettle();
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: '$text\n',
          selection: TextSelection.collapsed(offset: text.length),
        ),
      );
      await tester.pump();
    }

    Future<void> tapBack(WidgetTester tester) async {
      await tester.tap(find.byType(BackButton));
      // Short of the auto-save delay: long enough for the dialog to open.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('auto-save waits while the leave prompt is open', (
      tester,
    ) async {
      await pumpEditor(tester);
      await type(tester, 'hello');

      await tapBack(tester);
      expect(find.text('Unsaved changes'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      expect(uploads, 0);
      expect(find.text('Unsaved'), findsOneWidget);
      expect(find.text('Unsaved changes'), findsOneWidget);

      await tester.tap(find.text('Leave'));
      await tester.pumpAndSettle();
      expect(uploads, 0);
      expect(find.text('files'), findsOneWidget);
    });

    testWidgets('cancel keeps the edit unsaved and auto-save resumes', (
      tester,
    ) async {
      await pumpEditor(tester);
      await type(tester, 'hello');

      await tapBack(tester);
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(uploads, 0);
      expect(find.text('Unsaved'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(uploads, 1);
      expect(find.text('Unsaved'), findsNothing);
    });

    testWidgets('a save in flight lands before the prompt is asked', (
      tester,
    ) async {
      uploadGate = Completer<void>();
      await pumpEditor(tester);
      await type(tester, 'hello');
      await tester.pump(const Duration(seconds: 3));
      expect(uploads, 1);

      await tapBack(tester);
      expect(find.text('Unsaved changes'), findsNothing);

      uploadGate!.complete();
      await tester.pumpAndSettle();
      // The save left nothing unsaved, so there was nothing to ask about.
      expect(find.text('Unsaved changes'), findsNothing);
      expect(find.text('files'), findsOneWidget);
    });
  });

  // #5389: a failed auto-save flashed a message for 3 seconds and nothing
  // tried again. The editor now keeps the state on show and retries.
  group('save status', () {
    late int uploads;
    late Future<http.Response> Function() answer;

    setUp(() {
      uploads = 0;
      SharedPreferences.setMockInitialValues({});
      answerWith((request) {
        if (request.method != 'POST') return http.Response('', 200);
        uploads++;
        return answer();
      });
    });

    Future<void> pumpAndEdit(WidgetTester tester, Size size) async {
      setViewport(tester, size);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const DocumentEditorPage(
              filePath: 'a long document name.qdoc',
              startInEditMode: true,
            ),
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
      tester
          .widget<QuillEditor>(find.byType(QuillEditor))
          .controller
          .document
          .insert(0, 'x');
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
    }

    for (final size in [const Size(360, 640), const Size(1280, 800)]) {
      testWidgets('a failed auto-save waits and lands at ${size.width}', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        answer = () async => throw http.ClientException('no route');
        await pumpAndEdit(tester, size);

        final waiting = find.text('Waiting for Quark');
        expect(waiting, findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(
          tester.renderObject<RenderParagraph>(waiting).didExceedMaxLines,
          isFalse,
        );
        expect(tester.getSemantics(waiting), isSemantics(isLiveRegion: true));

        final failed = uploads;
        answer = () async => http.Response('', 200);
        await tester.pump(const Duration(minutes: 2));
        await tester.pumpAndSettle();
        expect(uploads, greaterThan(failed));
        expect(find.text('Saved'), findsOneWidget);
        handle.dispose();
      });

      testWidgets('a refusal stays, after Done too, at ${size.width}', (
        tester,
      ) async {
        answer = () async => http.Response('', 403);
        await pumpAndEdit(tester, size);
        expect(find.text("Couldn't save"), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);

        await tester.tap(
          find.byKey(
            ValueKey(
              size.width < 600 ? 'format_bar_done' : 'document_editor_done',
            ),
          ),
        );
        await tester.pumpAndSettle();
        final sent = uploads;
        await tester.pump(const Duration(minutes: 2));
        expect(uploads, sent);
        expect(find.text("Couldn't save"), findsOneWidget);

        answer = () async => http.Response('', 200);
        if (size.width < 600) {
          await tester.tap(find.byTooltip('More options'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Save now'));
        } else {
          await tester.tap(find.text('Save'));
        }
        await tester.pumpAndSettle();
        expect(uploads, sent + 1);
        expect(find.text('Read-only'), findsOneWidget);
      });
    }
  });
}

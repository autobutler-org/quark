import 'dart:convert';

import 'package:flutter/semantics.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/document_editor/document_editor_toolbar.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';
import '../support/fake_quark_http.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

Future<GoRouter> _pumpRoutedEditor(
  WidgetTester tester, {
  required String initialLocation,
  required List<RouteBase> routes,
  Size? size,
  bool withQuillLocalizations = true,
}) async {
  if (size != null) setViewport(tester, size);
  final router = GoRouter(initialLocation: initialLocation, routes: routes);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: withQuillLocalizations
          ? FlutterQuillLocalizations.localizationsDelegates
          : null,
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  // #1568: a freshly created doc opened read-only, so the user had to tap Edit
  // before typing into an empty page. Opening an existing doc stays read-only
  // (#939).
  group('edit mode', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<void> pumpEditor(WidgetTester tester, DocumentEditorPage page) =>
        _pumpRoutedEditor(
          tester,
          initialLocation: '/',
          routes: [GoRoute(path: '/', builder: (_, _) => page)],
          withQuillLocalizations: false,
        );

    testWidgets('an existing doc opens read-only', (tester) async {
      await pumpEditor(tester, const DocumentEditorPage(filePath: 'q1.qdoc'));

      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Done'), findsNothing);
    });

    testWidgets('a just-created doc opens in edit mode', (tester) async {
      await pumpEditor(
        tester,
        const DocumentEditorPage(filePath: 'q1.qdoc', startInEditMode: true),
      );

      expect(find.text('Done'), findsOneWidget);
      expect(find.text('Edit'), findsNothing);
    });
  });

  // #4380: one click on a read-only document drew the caret, but typing only
  // started after a second click.
  group('first tap focus', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      answer(200, {
        'ops': [
          {'insert': 'one two\n'},
        ],
      });
    });

    Future<FocusNode> pumpReadOnlyDoc(WidgetTester tester) async {
      await _pumpRoutedEditor(
        tester,
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const DocumentEditorPage(filePath: 'q1.qdoc'),
          ),
        ],
      );
      expect(find.text('Edit'), findsOneWidget);
      return tester.widget<QuillEditor>(find.byType(QuillEditor)).focusNode;
    }

    /// Records every time [node] loses focus from now on.
    List<String> focusLosses(FocusNode node) {
      final losses = <String>[];
      var had = node.hasFocus;
      void listener() {
        if (had && !node.hasFocus) losses.add('lost focus');
        had = node.hasFocus;
      }

      node.addListener(listener);
      addTearDown(() => node.removeListener(listener));
      return losses;
    }

    testWidgets(
      'a semantics tap on a read-only page focuses the editor at once',
      (tester) async {
        final editorFocus = await pumpReadOnlyDoc(tester);
        final losses = focusLosses(editorFocus);

        // The page's tap, the way the web engine delivers a click on it.
        tester.semantics.tap(
          find.semantics
              .ancestor(
                of: find.semantics.byLabel('one two'),
                matching: find.semantics.byAction(SemanticsAction.tap),
              )
              .first,
        );
        // Let the focus change apply, but draw no frame: the browser only lets
        // the click focus its text field while the click is being handled.
        await tester.idle();

        expect(find.text('Done'), findsNothing, reason: 'no frame drawn yet');
        expect(editorFocus.hasFocus, isTrue);

        await tester.pumpAndSettle();
        expect(find.text('Done'), findsOneWidget);
        expect(editorFocus.hasFocus, isTrue);
        expect(losses, isEmpty);
      },
      semanticsEnabled: true,
    );

    testWidgets('a click on a read-only page keeps the editor focused', (
      tester,
    ) async {
      final editorFocus = await pumpReadOnlyDoc(tester);
      final losses = focusLosses(editorFocus);

      await tester.tap(find.byType(QuillEditor));
      await tester.pumpAndSettle();

      expect(find.text('Done'), findsOneWidget);
      expect(editorFocus.hasFocus, isTrue);
      expect(losses, isEmpty, reason: 'no unfocus and refocus after the tap');
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.testTextInput.setClientArgs?['readOnly'], isFalse);
    });
  });

  // #2043: the word count sat at `0 words` while the user typed, and only
  // moved once Save rebuilt the page.
  group('word count', () {
    String? stored;

    setUp(() {
      stored = null;
      SharedPreferences.setMockInitialValues({});
      answerWith((request) {
        if (request.method == 'GET' && stored != null) {
          return http.Response(stored!, 200);
        }
        return http.Response('', 200);
      });
    });

    Future<void> pumpEditor(WidgetTester tester, DocumentEditorPage page) =>
        _pumpRoutedEditor(
          tester,
          initialLocation: '/',
          routes: [GoRoute(path: '/', builder: (_, _) => page)],
        );

    /// Types [text] at the end of the document the way the platform keyboard
    /// does: one editing-state update from the text input connection.
    Future<void> type(WidgetTester tester, String text) async {
      await tester.tap(find.byType(QuillEditor));
      await tester.pumpAndSettle();
      // Quill's editing value is the plain text, trailing newline included.
      final current = tester.testTextInput.editingState!['text'] as String;
      final body = current.substring(0, current.length - 1);
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: '$body$text\n',
          selection: TextSelection.collapsed(offset: body.length + text.length),
        ),
      );
      await tester.pump();
    }

    testWidgets('the count follows typing in a new doc, before any save', (
      tester,
    ) async {
      await pumpEditor(
        tester,
        const DocumentEditorPage(filePath: 'q1.qdoc', startInEditMode: true),
      );
      expect(find.text('0 words'), findsOneWidget);

      await type(tester, 'hello there world');
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('3 words'), findsOneWidget);
      expect(find.text('Unsaved'), findsOneWidget);
    });

    testWidgets('the count follows typing in an existing doc after Edit', (
      tester,
    ) async {
      stored = jsonEncode({
        'ops': [
          {'insert': 'one two\n'},
        ],
      });
      await pumpEditor(tester, const DocumentEditorPage(filePath: 'q1.qdoc'));
      expect(find.text('2 words'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('document_editor_edit')));
      await tester.pumpAndSettle();
      await type(tester, ' three');
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('3 words'), findsOneWidget);
    });
  });

  // #4228: on a phone the editor drew the page card scaled down, so the text
  // was about 11px, the bar carried five actions, and formatting hid in the
  // More menu. A phone now gets the text edge to edge at a readable size, a
  // bar of Find and More, and a format bar over the keyboard.
  group('phone layout', () {
    const phone = Size(360, 640);
    const desktop = Size(1280, 800);

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      answerWith((request) {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'ops': [
                {'insert': 'Dear neighbors\n'},
              ],
            }),
            200,
          );
        }
        return http.Response('', 200);
      });
    });

    Future<void> pumpEditor(
      WidgetTester tester,
      Size size, {
      bool startInEditMode = false,
    }) => _pumpRoutedEditor(
      tester,
      size: size,
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => DocumentEditorPage(
            filePath: 'letter.qdoc',
            startInEditMode: startInEditMode,
          ),
        ),
      ],
    );

    double? bodySize(WidgetTester tester) => tester
        .widget<QuillEditor>(find.byType(QuillEditor))
        .config
        .customStyles
        ?.paragraph
        ?.style
        .fontSize;

    Finder barActions() => find.descendant(
      of: find.byType(AppBar),
      matching: find.byWidgetPredicate(
        (w) => w is QuarkBarIconButton || w is QuarkBarChip,
      ),
    );

    Finder status() => find.byKey(const ValueKey('bar_title_status'));

    String statusText(WidgetTester tester) =>
        tester.widget<Text>(status()).data!;

    testWidgets('a phone reads at 16px or more, edge to edge', (tester) async {
      await pumpEditor(tester, phone);

      expect(bodySize(tester), greaterThanOrEqualTo(16));
      final page = tester.getRect(
        find.byKey(const ValueKey('document_layout_page')),
      );
      expect(page.left, 0);
      expect(page.right, phone.width);
    });

    testWidgets('a phone bar holds Find and More besides back', (tester) async {
      await pumpEditor(tester, phone);

      expect(barActions(), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('document_editor_find')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('document_editor_more')),
        findsOneWidget,
      );
      expect(find.byType(BackButton), findsOneWidget);
      expect(statusText(tester), 'Read-only');

      // Editing does not bring the wide bar's actions back.
      await tester.tap(find.byType(QuillEditor));
      await tester.pumpAndSettle();
      expect(barActions(), findsNWidgets(2));
      expect(statusText(tester), 'Saved');
    });

    testWidgets('the format bar sits above the keyboard', (tester) async {
      await pumpEditor(tester, phone, startInEditMode: true);
      expect(find.byType(DocumentEditorToolbar), findsNothing);

      const keyboard = 300.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();

      for (final key in [
        'format_bar_undo',
        'format_bar_bold',
        'format_bar_italic',
        'format_bar_heading',
        'format_bar_list',
        'format_bar_redo',
        'format_bar_done',
      ]) {
        final rect = tester.getRect(find.byKey(ValueKey(key)));
        expect(rect.bottom, lessThanOrEqualTo(phone.height - keyboard));
        expect(rect.height, greaterThanOrEqualTo(44));
      }
    });

    testWidgets('bold on the format bar bolds the selection', (tester) async {
      await pumpEditor(tester, phone, startInEditMode: true);
      final controller = tester
          .widget<QuillEditor>(find.byType(QuillEditor))
          .controller;
      controller.updateSelection(
        const TextSelection(baseOffset: 0, extentOffset: 4),
        ChangeSource.local,
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('format_bar_bold')));
      await tester.pump();

      expect(controller.document.toDelta().first.attributes, {'bold': true});
      expect(
        tester
            .widget<QuarkBarIconButton>(
              find.byKey(const ValueKey('format_bar_bold')),
            )
            .selected,
        isTrue,
      );
    });

    testWidgets('Done on the format bar goes back to reading', (tester) async {
      await pumpEditor(tester, phone, startInEditMode: true);

      await tester.tap(find.byKey(const ValueKey('format_bar_done')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('format_bar_done')), findsNothing);
      expect(statusText(tester), 'Read-only');
    });

    testWidgets('More holds what the phone bar and status strip gave up', (
      tester,
    ) async {
      await pumpEditor(tester, phone, startInEditMode: true);

      await tester.tap(find.byKey(const ValueKey('document_editor_more')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('document_more_save')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('document_more_autosave')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('document_more_dark_page')),
        findsOneWidget,
      );
      expect(find.text('2 words'), findsOneWidget);
      expect(find.text('Private'), findsOneWidget);
      expect(find.text('Download as Word'), findsOneWidget);
      expect(find.text('Other formats…'), findsOneWidget);
    });

    testWidgets('a wide screen keeps the page card and the full toolbar', (
      tester,
    ) async {
      await pumpEditor(tester, desktop, startInEditMode: true);

      expect(bodySize(tester), QuarkDocumentLayout.wideBodyFontSize);
      expect(find.byType(DocumentEditorToolbar), findsOneWidget);
      expect(find.byKey(const ValueKey('format_bar_bold')), findsNothing);
      expect(status(), findsNothing);
      expect(
        tester.getRect(find.byKey(const ValueKey('document_layout_page'))).left,
        greaterThan(0),
      );

      await tester.tap(find.byKey(const ValueKey('document_editor_more')));
      await tester.pumpAndSettle();
      expect(find.text('Download as Word'), findsOneWidget);
      expect(find.text('Other formats…'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('document_more_autosave')),
        findsNothing,
      );
    });

    testWidgets('a soft keyboard gets the markdown shortcuts', (tester) async {
      await pumpEditor(tester, phone, startInEditMode: true);

      for (final typed in ['*', '*a', '*a*']) {
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: '${typed}Dear neighbors\n',
            selection: TextSelection.collapsed(offset: typed.length),
          ),
        );
        await tester.pump();
      }

      final document = tester
          .widget<QuillEditor>(find.byType(QuillEditor))
          .controller
          .document;
      expect(document.toDelta().toJson(), [
        {
          'insert': 'a',
          'attributes': {'italic': true},
        },
        {'insert': 'Dear neighbors\n'},
      ]);
      await tester.pumpAndSettle(const Duration(seconds: 3));
    });
  });

  // #2107: the title of an open document renames the file, as a sheet's does.
  group('rename', () {
    /// Makes the editor's save upload fail as a refused connection would.
    var refuseUploads = false;

    setUp(() async {
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        sessionToken: 'a-token',
      );
      addTearDown(() => AppSettings.instance.setSessionToken(null));
      final doc = jsonEncode({
        'ops': [
          {'insert': 'Hello\n'},
        ],
      });
      refuseUploads = false;
      answerWith((request) {
        if (refuseUploads &&
            request.url.path.startsWith('$apiBasePath/files/upload')) {
          throw http.ClientException('refused');
        }
        // The editor downloads the doc and, to rename it, lists its folder.
        if (request.url.path.endsWith('/download')) {
          return http.Response(doc, 200);
        }
        if (request.method == 'GET') return http.Response('[]', 200);
        return http.Response('{}', 200);
      });
    });

    String location(GoRouter router) =>
        router.routeInformationProvider.value.uri.toString();

    Future<GoRouter> pumpRoutedEditor(
      WidgetTester tester, {
      String location = '/docs/reports/budget.qdoc',
    }) => _pumpRoutedEditor(
      tester,
      size: const Size(1280, 800),
      initialLocation: location,
      routes: [
        GoRoute(
          path: '${AppRoutes.docs}/:path(.*)',
          builder: (_, state) => DocumentEditorPage(
            filePath: state.pathParameters['path'] ?? '',
            deviceSerial: state.uri.queryParameters['serial'] ?? '',
          ),
        ),
      ],
    );

    testWidgets('the title offers rename, and cancel leaves the doc', (
      tester,
    ) async {
      final router = await pumpRoutedEditor(tester);

      expect(find.byKey(const ValueKey('doc_rename_title')), findsOneWidget);
      expect(find.byTooltip('Rename'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('doc_rename_title')));
      await tester.pumpAndSettle();
      expect(find.text('Rename document'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Rename document'), findsNothing);
      expect(location(router), AppRoutes.docFile('reports/budget.qdoc'));
      expect(find.text('budget'), findsOneWidget);
    });

    testWidgets('renaming the title follows the new name', (tester) async {
      final router = await pumpRoutedEditor(tester);

      await tester.tap(find.byKey(const ValueKey('doc_rename_title')));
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

      expect(location(router), AppRoutes.docFile('reports/forecast.qdoc'));
      expect(find.text('forecast'), findsOneWidget);
      expect(find.text('budget'), findsNothing);
    });

    testWidgets('renaming keeps the page the doc was opened from (#2403)', (
      tester,
    ) async {
      final router = await pumpRoutedEditor(
        tester,
        location: '/docs/reports/budget.qdoc?from=/docs',
      );

      await tester.tap(find.byKey(const ValueKey('doc_rename_title')));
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

      expect(location(router), '/docs/reports/forecast.qdoc?from=/docs');
    });

    testWidgets('a failed save does not rename', (tester) async {
      final router = await pumpRoutedEditor(tester);
      refuseUploads = true;

      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      tester
          .widget<QuillEditor>(find.byType(QuillEditor))
          .controller
          .document
          .insert(0, 'x');
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('doc_rename_title')));
      await tester.pumpAndSettle();

      expect(find.text('Rename document'), findsNothing);
      expect(
        find.text(
          Errors.message(http.ClientException('refused'), 'save the document'),
        ),
        findsOneWidget,
      );
      expect(location(router), AppRoutes.docFile('reports/budget.qdoc'));
    });
  });
}

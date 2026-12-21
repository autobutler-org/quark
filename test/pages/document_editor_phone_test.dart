import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/widgets/document_editor/document_editor_toolbar.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #4228: on a phone the editor drew the page card scaled down, so the text
/// was about 11px, the bar carried five actions, and formatting hid in the
/// More menu. A phone now gets the text edge to edge at a readable size, a
/// bar of Find and More, and a format bar over the keyboard.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const phone = Size(360, 640);
  const desktop = Size(1280, 800);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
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

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  Future<void> pumpEditor(
    WidgetTester tester,
    Size size, {
    bool startInEditMode = false,
  }) async {
    setViewport(tester, size);
    final router = GoRouter(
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

  String statusText(WidgetTester tester) => tester.widget<Text>(status()).data!;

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
    expect(find.byKey(const ValueKey('document_editor_find')), findsOneWidget);
    expect(find.byKey(const ValueKey('document_editor_more')), findsOneWidget);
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
    expect(find.text('Export as PDF'), findsOneWidget);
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
    expect(find.text('Export as PDF'), findsOneWidget);
    expect(find.byKey(const ValueKey('document_more_autosave')), findsNothing);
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
}

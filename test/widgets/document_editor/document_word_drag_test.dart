import 'package:flutter/gestures.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/document_editor/document_page_frame.dart';
import 'package:quark_widgets/quark_widgets.dart';

// A drag that begins with a double-click selects whole words in Docs, as it
// does in every other text field (#5716).
void main() {
  const text = 'alpha bravo charlie delta\necho foxtrot golf\n';
  late QuillController controller;
  late FocusNode focus;
  late ScrollController scroll;

  setUp(() {
    controller = QuillController(
      document: Document()..insert(0, text.trimRight()),
      selection: const TextSelection.collapsed(offset: 0),
    );
    focus = FocusNode();
    scroll = ScrollController();
  });

  tearDown(() {
    controller.dispose();
    focus.dispose();
    scroll.dispose();
  });

  Future<void> pump(WidgetTester tester, {bool isReadOnly = false}) async {
    controller.readOnly = isReadOnly;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [FlutterQuillLocalizations.delegate],
        home: Scaffold(
          body: DocumentPageFrame(
            controller: controller,
            editorFocus: focus,
            scrollController: scroll,
            darkPage: false,
            themeColor: QuarkThemeColor.classic,
            isReadOnly: isReadOnly,
            onTap: () {},
            onKeyPressed: (_, _) => null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Where the letter [within] letters into [word] is drawn, a quarter of the
  /// way across it.
  Offset at(WidgetTester tester, String word, [int within = 1]) {
    final editor = tester
        .state<QuillRawEditorState>(find.byType(QuillRawEditor))
        .renderEditor;
    final offset = text.indexOf(word) + within;
    final left = editor.getLocalRectForCaret(TextPosition(offset: offset));
    final right = editor.getLocalRectForCaret(
      TextPosition(offset: offset + 1, affinity: TextAffinity.upstream),
    );
    return editor.localToGlobal(
      Offset(left.left + (right.left - left.left) / 4, left.center.dy),
    );
  }

  String selected() => controller.selection.textInside(text);

  /// Clicks [word] and holds the button down on a second click.
  Future<TestGesture> doubleClick(WidgetTester tester, Offset where) async {
    await tester.tapAt(where, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    final mouse = await tester.startGesture(
      where,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 50));
    return mouse;
  }

  Future<void> drag(WidgetTester tester, TestGesture mouse, Offset to) async {
    await mouse.moveTo(to);
    // Quill holds drag updates back for 50 ms.
    await tester.pump(const Duration(milliseconds: 60));
  }

  Future<void> release(WidgetTester tester, TestGesture mouse) async {
    await mouse.up();
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
  }

  testWidgets('double-click and drag grows and shrinks by whole words', (
    tester,
  ) async {
    await pump(tester);
    final mouse = await doubleClick(tester, at(tester, 'bravo', 2));

    await drag(tester, mouse, at(tester, 'bravo', 3));
    expect(selected(), 'bravo');
    await drag(tester, mouse, at(tester, 'charlie', 2));
    expect(selected(), 'bravo charlie');
    await drag(tester, mouse, at(tester, 'delta'));
    expect(selected(), 'bravo charlie delta');
    await drag(tester, mouse, at(tester, 'charlie', 5));
    expect(selected(), 'bravo charlie');

    await release(tester, mouse);
    expect(selected(), 'bravo charlie');
  }, variant: TargetPlatformVariant.desktop());

  testWidgets(
    'the first word stays selected when the drag turns back past it',
    (tester) async {
      await pump(tester);
      final mouse = await doubleClick(tester, at(tester, 'charlie', 3));

      await drag(tester, mouse, at(tester, 'delta', 2));
      expect(selected(), 'charlie delta');
      await drag(tester, mouse, at(tester, 'charlie', 3));
      expect(selected(), 'charlie');
      await drag(tester, mouse, at(tester, 'bravo', 4));
      expect(selected(), 'bravo charlie');
      await drag(tester, mouse, at(tester, 'alpha', 2));
      expect(selected(), 'alpha bravo charlie');

      await release(tester, mouse);
      expect(selected(), 'alpha bravo charlie');
    },
  );

  testWidgets('words are selected across paragraphs, both ways', (
    tester,
  ) async {
    await pump(tester);
    var mouse = await doubleClick(tester, at(tester, 'delta', 2));
    await drag(tester, mouse, at(tester, 'foxtrot', 2));
    expect(selected(), 'delta\necho foxtrot');
    await release(tester, mouse);

    mouse = await doubleClick(tester, at(tester, 'foxtrot', 2));
    await drag(tester, mouse, at(tester, 'charlie', 2));
    expect(selected(), 'charlie delta\necho foxtrot');
    await release(tester, mouse);
  });

  testWidgets('letting go at once keeps the last word dragged to', (
    tester,
  ) async {
    await pump(tester);
    final mouse = await doubleClick(tester, at(tester, 'bravo', 2));
    await mouse.moveTo(at(tester, 'charlie', 2));
    await release(tester, mouse);
    expect(selected(), 'bravo charlie');
  });

  testWidgets('a read-only document selects words the same way', (
    tester,
  ) async {
    await pump(tester, isReadOnly: true);
    final mouse = await doubleClick(tester, at(tester, 'bravo', 2));
    await drag(tester, mouse, at(tester, 'charlie', 2));
    expect(selected(), 'bravo charlie');
    await release(tester, mouse);
  });

  testWidgets('a double-click with no drag selects one word', (tester) async {
    await pump(tester);
    for (final within in [0, 2, 4]) {
      final mouse = await doubleClick(tester, at(tester, 'bravo', within));
      await release(tester, mouse);
      expect(selected(), 'bravo', reason: 'letter $within');
    }
  });

  testWidgets('a click and drag still selects by letter', (tester) async {
    await pump(tester);
    final mouse = await tester.startGesture(
      at(tester, 'bravo', 2),
      kind: PointerDeviceKind.mouse,
    );
    await drag(tester, mouse, at(tester, 'charlie', 3));
    await release(tester, mouse);
    expect(selected(), 'avo cha');
  });

  testWidgets('a click, a pause, then a click and drag selects by letter', (
    tester,
  ) async {
    await pump(tester);
    final where = at(tester, 'bravo', 2);
    await tester.tapAt(where, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 500));
    final mouse = await tester.startGesture(
      where,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 50));
    await drag(tester, mouse, at(tester, 'charlie', 3));
    await release(tester, mouse);
    expect(selected(), 'avo cha');
  });
}

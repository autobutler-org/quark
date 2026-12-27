import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart' as dt;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// A drag that begins with a double-click selects whole words in every kind
/// of text input Quark has (#5716). The Docs editor has its own test,
/// `document_editor/document_word_drag_test.dart`.
void main() {
  const text = 'alpha bravo charlie delta';

  Future<void> pump(WidgetTester tester, Widget child) async {
    setViewport(tester, const Size(1280, 800));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(body: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Double-clicks and drags in [field], which holds [text].
  Future<void> expectWordDrag(WidgetTester tester, Finder field) async {
    final state = tester.state<EditableTextState>(field);
    final render = state.renderEditable;
    Offset at(String word) {
      final caret = render.getLocalRectForCaret(
        TextPosition(offset: text.indexOf(word) + 2),
      );
      return render.localToGlobal(caret.center + const Offset(1, 0));
    }

    String selected() {
      final value = state.textEditingValue;
      return value.selection.textInside(value.text);
    }

    Future<TestGesture> doubleClick(String word) async {
      // Past the last click, or this one would be its double.
      await tester.pump(const Duration(seconds: 1));
      await tester.tapAt(at(word), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      final mouse = await tester.startGesture(
        at(word),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 50));
      return mouse;
    }

    Future<void> drag(TestGesture mouse, String word) async {
      await mouse.moveTo(at(word));
      await tester.pump(const Duration(milliseconds: 60));
    }

    var mouse = await doubleClick('bravo');
    await drag(mouse, 'charlie');
    expect(selected(), 'bravo charlie');
    await drag(mouse, 'delta');
    expect(selected(), 'bravo charlie delta');
    await drag(mouse, 'charlie');
    expect(selected(), 'bravo charlie');
    await mouse.up();
    await tester.pump();
    expect(selected(), 'bravo charlie');

    mouse = await doubleClick('charlie');
    await drag(mouse, 'delta');
    expect(selected(), 'charlie delta');
    await drag(mouse, 'bravo');
    expect(selected(), 'bravo charlie');
    await drag(mouse, 'alpha');
    expect(selected(), 'alpha bravo charlie');
    await mouse.up();
    await tester.pump(const Duration(seconds: 1));
    expect(selected(), 'alpha bravo charlie');
  }

  for (final (name, maxLines) in [('single-line', 1), ('multi-line', null)]) {
    testWidgets('a $name text field', (tester) async {
      final controller = TextEditingController(text: text);
      addTearDown(controller.dispose);
      await pump(tester, TextField(controller: controller, maxLines: maxLines));
      await expectWordDrag(tester, find.byType(EditableText));
    }, variant: TargetPlatformVariant.desktop());
  }

  testWidgets('the chat composer', (tester) async {
    await pump(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkMessageComposer(initialText: text, onSend: (_) {}),
      ),
    );
    await expectWordDrag(tester, find.byType(EditableText));
  }, variant: TargetPlatformVariant.desktop());

  group('a spreadsheet', () {
    late DataSheetController sheet;

    Future<void> edit(WidgetTester tester) async {
      final table = dt.DataTable([
        dt.DataRow([dt.DataCell(text), dt.DataCell('')]),
      ]);
      sheet = DataSheetController.fromTable(table, columnWidths: [400, 100]);
      addTearDown(sheet.dispose);
      await pump(tester, DataSheet(table: table, controller: sheet));
      await tester.tap(find.byKey(const ValueKey('r0c0')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.pumpAndSettle();
    }

    testWidgets('cell', (tester) async {
      await edit(tester);
      await expectWordDrag(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('r0c0')),
          matching: find.byType(EditableText),
        ),
      );
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('formula bar', (tester) async {
      await edit(tester);
      await expectWordDrag(
        tester,
        find.descendant(
          of: find.byType(DataSheetFormulaBar),
          matching: find.byType(EditableText),
        ),
      );
    }, variant: TargetPlatformVariant.desktop());
  });

  testWidgets('text on a slide', (tester) async {
    final deck = SlideDocumentNotifier(
      Presentation(
        slides: [
          Slide(
            id: 's',
            elements: [
              TextBox(
                id: 'title',
                frame: ElementFrame(x: 100, y: 100, width: 1700, height: 300),
                paragraphs: const [
                  TextParagraph([TextRun(text, fontSize: 72)]),
                ],
              ),
            ],
          ),
        ],
      ),
    );
    final editing = SlideTextEditingController(fontFamilies: const ['Inter']);
    addTearDown(deck.dispose);
    addTearDown(editing.dispose);
    var selection = <String>{};
    await pump(
      tester,
      StatefulBuilder(
        builder: (context, setState) => SlideCanvas(
          document: deck,
          slideId: 's',
          selection: selection,
          onSelectionChanged: (ids) => setState(() => selection = ids),
          textEditing: editing,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('slide_element_title')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(editing.isEditing, isTrue);
    await expectWordDrag(tester, find.byType(EditableText));
  }, variant: TargetPlatformVariant.desktop());
}

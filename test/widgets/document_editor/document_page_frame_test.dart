import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/document_editor/document_page_frame.dart';
import 'package:quark_widgets/quark_widgets.dart';

// The editor page, and the two things about it that have to match what a
// writer expects from any other document editor: a caret only where typing
// works (#1853), and Tab indenting the block rather than dropping a literal
// tab character into the line (#1855).
void main() {
  late QuillController controller;
  late FocusNode editorFocus;
  late ScrollController scrollController;

  setUp(() {
    controller = QuillController.basic();
    editorFocus = FocusNode();
    scrollController = ScrollController();
  });

  tearDown(() {
    controller.dispose();
    editorFocus.dispose();
    scrollController.dispose();
  });

  Future<void> pumpFrame(
    WidgetTester tester, {
    required bool isReadOnly,
    VoidCallback? onTap,
  }) async {
    controller.readOnly = isReadOnly;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [FlutterQuillLocalizations.delegate],
        home: Scaffold(
          body: DocumentPageFrame(
            controller: controller,
            editorFocus: editorFocus,
            scrollController: scrollController,
            darkPage: false,
            themeColor: QuarkThemeColor.classic,
            isReadOnly: isReadOnly,
            onTap: onTap ?? () {},
            onKeyPressed: (_, _) => null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool? shownCursor(WidgetTester tester) =>
      tester.widget<QuillEditor>(find.byType(QuillEditor)).config.showCursor;

  /// The attributes on the line the caret is on. Quill hangs block attributes
  /// off the line's newline, so `indent` shows up there.
  Map<String, dynamic> lineAttributes(QuillController controller) {
    for (final op in controller.document.toDelta().toJson()) {
      if (op['insert'] == '\n') {
        return (op['attributes'] as Map<String, dynamic>?) ?? {};
      }
    }
    return {};
  }

  testWidgets('draws no caret while the document is read-only', (
    WidgetTester tester,
  ) async {
    await pumpFrame(tester, isReadOnly: true);

    expect(shownCursor(tester), isFalse);
  });

  testWidgets('draws a caret once the document is editable', (
    WidgetTester tester,
  ) async {
    await pumpFrame(tester, isReadOnly: false);

    expect(shownCursor(tester), isTrue);
  });

  // Tab indents the block instead of dropping a literal tab character into
  // the line, which is what flutter_quill does unless asked otherwise (#1855).
  testWidgets('indents the current block on Tab', (WidgetTester tester) async {
    await pumpFrame(tester, isReadOnly: false);
    editorFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(lineAttributes(controller), containsPair('indent', 1));
    expect(controller.document.toPlainText(), isNot(contains('\t')));
  });

  testWidgets('unindents on Shift+Tab', (WidgetTester tester) async {
    await pumpFrame(tester, isReadOnly: false);
    editorFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    expect(lineAttributes(controller), isNot(contains('indent')));
  });

  /// Puts [text] in the document as a code block and selects [selection].
  Future<void> typeCodeBlock(
    WidgetTester tester,
    String text,
    TextSelection selection,
  ) async {
    await pumpFrame(tester, isReadOnly: false);
    controller
      ..replaceText(0, 0, text, selection)
      ..formatSelection(Attribute.codeBlock);
    editorFocus.requestFocus();
    await tester.pump();
  }

  Future<void> shiftTab(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
  }

  // In a code block, Tab indents the code the way a code editor does. Indenting
  // the block instead gave its lines outline numbering (a., i., ...) in the
  // gutter, as if they were nested list items.
  testWidgets('Tab in a code block indents the text, not the block', (
    WidgetTester tester,
  ) async {
    await typeCodeBlock(
      tester,
      'code',
      const TextSelection.collapsed(offset: 0),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(lineAttributes(controller), isNot(contains('indent')));
    expect(lineAttributes(controller), containsPair('code-block', true));
    expect(controller.document.toPlainText(), '\tcode\n');
    expect(controller.selection, const TextSelection.collapsed(offset: 1));
  });

  testWidgets('Shift+Tab in a code block removes leading indentation', (
    WidgetTester tester,
  ) async {
    await typeCodeBlock(
      tester,
      '\tcode',
      const TextSelection.collapsed(offset: 3),
    );

    await shiftTab(tester);

    expect(lineAttributes(controller), isNot(contains('indent')));
    expect(controller.document.toPlainText(), 'code\n');
    expect(controller.selection, const TextSelection.collapsed(offset: 2));
  });

  testWidgets('Tab and Shift+Tab indent every selected code line', (
    WidgetTester tester,
  ) async {
    await typeCodeBlock(
      tester,
      'a\nb',
      const TextSelection(baseOffset: 0, extentOffset: 3),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(controller.document.toPlainText(), '\ta\n\tb\n');
    expect(
      controller.selection,
      const TextSelection(baseOffset: 0, extentOffset: 5),
    );

    await shiftTab(tester);

    expect(controller.document.toPlainText(), 'a\nb\n');
    expect(controller.document.toDelta().toJson(), [
      {'insert': 'a'},
      {
        'insert': '\n',
        'attributes': {'code-block': true},
      },
      {'insert': 'b'},
      {
        'insert': '\n',
        'attributes': {'code-block': true},
      },
    ]);
  });

  /// The left edge of the line whose text is exactly [text].
  double lineLeft(WidgetTester tester, String text) => tester
      .getTopLeft(
        find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == text,
        ),
      )
      .dx;

  // One nesting level moved an item right by one font size, 14px, which reads
  // as a sibling rather than a child. Each level now steps by two (#2464).
  for (final list in ['bullet', 'ordered', 'unchecked']) {
    testWidgets('a nested $list item steps 28px right per level', (
      WidgetTester tester,
    ) async {
      controller.document = Document.fromJson([
        {'insert': 'one'},
        {
          'insert': '\n',
          'attributes': {'list': list},
        },
        {'insert': 'two'},
        {
          'insert': '\n',
          'attributes': {'list': list, 'indent': 1},
        },
        {'insert': 'six'},
        {
          'insert': '\n',
          'attributes': {'list': list, 'indent': 2},
        },
      ]);
      await pumpFrame(tester, isReadOnly: true);

      final one = lineLeft(tester, 'one');
      final two = lineLeft(tester, 'two');
      final six = lineLeft(tester, 'six');

      expect(two - one, 28);
      expect(six - two, 28);
    });
  }

  testWidgets('an indented paragraph steps the same 28px per level', (
    WidgetTester tester,
  ) async {
    controller.document = Document.fromJson([
      {'insert': 'one\ntwo'},
      {
        'insert': '\n',
        'attributes': {'indent': 1},
      },
    ]);
    await pumpFrame(tester, isReadOnly: true);

    expect(lineLeft(tester, 'two') - lineLeft(tester, 'one'), 28);
  });

  testWidgets('reports a tap on the page so the caller can start editing', (
    WidgetTester tester,
  ) async {
    var taps = 0;
    await pumpFrame(tester, isReadOnly: true, onTap: () => taps++);

    await tester.tap(find.byType(QuillEditor));
    await tester.pump();

    expect(taps, 1);
  });

  // With semantics on, the web engine routes typing only into the DOM element
  // of a focused, enabled text-field semantics node (#3743, #4674).
  testWidgets('exposes a focused text field to semantics while editing', (
    WidgetTester tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await pumpFrame(tester, isReadOnly: false);
      editorFocus.requestFocus();
      // Focus lands in a microtask after the first frame; the second shows it.
      await tester.pump();
      await tester.pump();

      expect(
        tester.getSemantics(find.byType(QuillEditor)),
        isSemantics(
          isTextField: true,
          isMultiline: true,
          isFocused: true,
          isEnabled: true,
          hasFocusAction: true,
        ),
      );

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'hello\n',
          selection: TextSelection.collapsed(offset: 5),
        ),
      );
      await tester.pump();
      expect(controller.document.toPlainText(), 'hello\n');
    } finally {
      semantics.dispose();
    }
  });

  // flutter_quill skips attaching its focus listener when mounted read-only.
  // Leaving edit mode without closing the connection left the next edit
  // reusing a stale connection with an empty web textarea (#4674).
  testWidgets(
    'closes and reopens text input across read-only toggles with semantics on',
    (WidgetTester tester) async {
      final semantics = tester.ensureSemantics();
      try {
        controller.document = Document.fromJson([
          {'insert': 'Hello doc\n'},
        ]);
        await pumpFrame(tester, isReadOnly: true);

        // Enter edit mode the way DocumentEditorPage._enterEditMode does:
        // request focus before the frame that updates QuillRawEditor to
        // readOnly: false, and verify the attached client is editable.
        controller.readOnly = false;
        editorFocus.requestFocus();
        await pumpFrame(tester, isReadOnly: false);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(tester.testTextInput.setClientArgs?['readOnly'], isFalse);

        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'AHello doc\n',
            selection: TextSelection.collapsed(offset: 1),
          ),
        );
        await tester.pump();
        expect(controller.document.toPlainText(), 'AHello doc\n');

        // Exit edit mode: the connection must close so the next edit sends a
        // fresh editing state to the new web textarea.
        editorFocus.unfocus();
        await pumpFrame(tester, isReadOnly: true);
        expect(tester.testTextInput.hasAnyClients, isFalse);

        // Re-enter edit mode (with focus landing after the frame) and type
        // again.
        await pumpFrame(tester, isReadOnly: false);
        editorFocus.requestFocus();
        await tester.pump();
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(tester.testTextInput.setClientArgs?['readOnly'], isFalse);
        expect(tester.testTextInput.editingState?['text'], 'AHello doc\n');

        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'BAHello doc\n',
            selection: TextSelection.collapsed(offset: 1),
          ),
        );
        await tester.pump();
        expect(controller.document.toPlainText(), 'BAHello doc\n');
      } finally {
        semantics.dispose();
      }
    },
  );

  // On web, a DOM blur (e.g. clicking a toolbar button) deactivates
  // SemanticsTextEditingStrategy while editorFocus stays focused. Refocusing
  // the textarea fires SemanticsAction.focus, which must refresh the text
  // input connection so the engine can re-activate it (#4674).
  testWidgets(
    'refreshes text input when semantics focus lands on an already-focused editor',
    (WidgetTester tester) async {
      final semantics = tester.ensureSemantics();
      try {
        controller.document = Document.fromJson([
          {'insert': 'Hello\n'},
        ]);
        await pumpFrame(tester, isReadOnly: false);
        editorFocus.requestFocus();
        await tester.pump();
        await tester.pump();
        expect(editorFocus.hasFocus, isTrue);

        final beforeShows = tester.testTextInput.log
            .where((call) => call.method == 'TextInput.show')
            .length;

        final textFieldNode = find.semantics
            .byFlag(SemanticsFlag.isTextField)
            .evaluate()
            .single;
        textFieldNode.owner!.performAction(
          textFieldNode.id,
          SemanticsAction.focus,
        );
        await tester.pump();

        final afterShows = tester.testTextInput.log
            .where((call) => call.method == 'TextInput.show')
            .length;
        expect(afterShows, greaterThan(beforeShows));
        expect(tester.testTextInput.isVisible, isTrue);

        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'Hello!\n',
            selection: TextSelection.collapsed(offset: 6),
          ),
        );
        await tester.pump();
        expect(controller.document.toPlainText(), 'Hello!\n');
      } finally {
        semantics.dispose();
      }
    },
  );
}

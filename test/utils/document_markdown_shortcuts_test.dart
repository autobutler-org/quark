import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/document_markdown_shortcuts.dart';

// The shortcut events are dispatched by flutter_quill's key handling, which
// needs a live editor. These drive the same two loops by hand — the space one
// matches the line's first leaf against `character`, the character one matches
// the key — so the handlers themselves are under test without a widget.
void main() {
  late QuillController controller;

  setUp(() => controller = QuillController.basic());
  tearDown(() => controller.dispose());

  /// Puts [text] on the (single, empty) document line with the caret after it.
  void typed(String text) {
    controller.document.insert(0, text);
    controller.updateSelection(
      TextSelection.collapsed(offset: text.length),
      ChangeSource.local,
    );
  }

  /// The space key, as [EditorKeyboardShortcuts] dispatches it.
  bool pressSpace() {
    final line = controller.document
        .queryChild(controller.selection.baseOffset)
        .node;
    if (line is! Line || line.isEmpty) return false;
    final first = line.first;
    if (first is! QuillText) return false;
    for (final event in documentSpaceShortcuts) {
      if (event.character == first.value && event.execute(first, controller)) {
        return true;
      }
    }
    return false;
  }

  /// A printable key, as [EditorKeyboardShortcuts] dispatches it.
  bool press(String character) {
    for (final event in documentCharacterShortcuts) {
      if (event.character == character && event.execute(controller)) {
        return true;
      }
    }
    return false;
  }

  /// The attributes on the line the caret is on. Quill hangs block attributes
  /// off the line's newline, so this is where `list`, `blockquote` and friends
  /// show up.
  Map<String, dynamic> lineAttributes() {
    for (final op in controller.document.toDelta().toJson()) {
      if (op['insert'] == '\n') {
        return (op['attributes'] as Map<String, dynamic>?) ?? {};
      }
    }
    return {};
  }

  String plainText() => controller.document.toPlainText();

  group('space shortcuts', () {
    test('1. starts a numbered list', () {
      typed('1.');

      expect(pressSpace(), isTrue);
      expect(lineAttributes(), containsPair('list', 'ordered'));
      expect(plainText().trim(), isEmpty);
    });

    test('- starts a bullet list', () {
      typed('-');

      expect(pressSpace(), isTrue);
      expect(lineAttributes(), containsPair('list', 'bullet'));
    });

    for (final alias in ['*', '+']) {
      test('$alias starts a bullet list too', () {
        typed(alias);

        expect(pressSpace(), isTrue);
        expect(lineAttributes(), containsPair('list', 'bullet'));
        expect(plainText().trim(), isEmpty);
      });
    }

    test('# through ### start headings', () {
      for (final (hashes, level) in [('#', 1), ('##', 2), ('###', 3)]) {
        controller.dispose();
        controller = QuillController.basic();
        typed(hashes);

        expect(pressSpace(), isTrue, reason: hashes);
        expect(lineAttributes(), containsPair('header', level), reason: hashes);
      }
    });

    test('> starts a blockquote', () {
      typed('>');

      expect(pressSpace(), isTrue);
      expect(lineAttributes(), containsPair('blockquote', true));
      expect(plainText().trim(), isEmpty);
    });

    for (final box in ['[]', '[ ]']) {
      test('$box starts an unchecked checkbox', () {
        typed(box);

        expect(pressSpace(), isTrue);
        expect(lineAttributes(), containsPair('list', 'unchecked'));
        expect(plainText().trim(), isEmpty);
      });
    }

    test('a space before the syntax, not after it, is just a space', () {
      typed('1.');
      controller.updateSelection(
        const TextSelection.collapsed(offset: 0),
        ChangeSource.local,
      );

      expect(pressSpace(), isFalse);
      expect(plainText().trim(), '1.');
    });

    test('leaves a line that only looks like a shortcut alone', () {
      typed('todo');

      expect(pressSpace(), isFalse);
      expect(lineAttributes(), isEmpty);
      expect(plainText().trim(), 'todo');
    });
  });

  group('character shortcuts', () {
    test('a third backtick opens a code block', () {
      typed('``');

      expect(press('`'), isTrue);
      expect(lineAttributes(), containsPair('code-block', true));
      expect(plainText().trim(), isEmpty);
    });

    test('the code fence does not swallow inline code', () {
      typed('`code');

      expect(press('`'), isTrue);
      expect(lineAttributes(), isNot(contains('code-block')));
      expect(plainText().trim(), 'code');
    });

    test('a backtick mid-sentence is just a backtick', () {
      typed('a fence like ``');

      expect(press('`'), isFalse);
      expect(lineAttributes(), isEmpty);
    });

    test('** wraps the word in bold', () {
      typed('say **bold*');

      expect(press('*'), isTrue);
      expect(plainText().trim(), 'say bold');
    });

    test('* on its own is left for the italic shortcut to miss', () {
      typed('say *word');

      expect(press('*'), isTrue);
      expect(plainText().trim(), 'say word');
    });
  });

  // A phone's soft keyboard commits text through the platform input
  // connection and sends no key event (#1866).
  group('typed on a soft keyboard', () {
    Future<void> pumpEditor(WidgetTester tester) async {
      controller.onReplaceText = documentTypedShortcuts(controller);
      final focus = FocusNode();
      final scroll = ScrollController();
      addTearDown(focus.dispose);
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [FlutterQuillLocalizations.delegate],
          home: Scaffold(
            body: QuillEditor.basic(
              controller: controller,
              focusNode: focus,
              scrollController: scroll,
            ),
          ),
        ),
      );
      focus.requestFocus();
      await tester.pumpAndSettle();
    }

    /// Commits [text] a character at a time, each on top of the text the
    /// editor and the keyboard last agreed on.
    Future<void> commit(WidgetTester tester, String text) async {
      final client =
          tester.state(find.byType(QuillRawEditor)) as TextInputClient;
      for (final character in text.characters) {
        final value = client.currentTextEditingValue!;
        tester.testTextInput.updateEditingValue(
          value.replaced(value.selection, character),
        );
        await tester.pump();
      }
    }

    for (final (typed, attribute, value) in [
      ('1. ', 'list', 'ordered'),
      ('- ', 'list', 'bullet'),
      ('* ', 'list', 'bullet'),
      ('+ ', 'list', 'bullet'),
      ('# ', 'header', 1),
      ('## ', 'header', 2),
      ('### ', 'header', 3),
      ('> ', 'blockquote', true),
      ('[] ', 'list', 'unchecked'),
      ('[ ] ', 'list', 'unchecked'),
      ('```', 'code-block', true),
    ]) {
      testWidgets('"$typed" formats the line and disappears', (tester) async {
        await pumpEditor(tester);
        await commit(tester, '${typed}x');

        expect(plainText(), 'x\n');
        expect(lineAttributes(), {attribute: value});
      });
    }

    for (final (typed, attribute) in [
      ('**b**', 'bold'),
      ('__b__', 'bold'),
      ('*b*', 'italic'),
      ('`b`', 'code'),
      ('~b~', 'strike'),
    ]) {
      testWidgets('"$typed" formats the word', (tester) async {
        await pumpEditor(tester);
        await commit(tester, 'a $typed');

        expect(controller.document.toDelta().toJson(), [
          {'insert': 'a '},
          {
            'insert': 'b',
            'attributes': {attribute: true},
          },
          {'insert': '\n'},
        ]);
      });
    }

    testWidgets('ordinary typing lands as typed', (tester) async {
      await pumpEditor(tester);
      const text = 'a - b # c 2 * 3 [ ] 😀 ';
      await commit(tester, text);

      expect(controller.document.toDelta().toJson(), [
        {'insert': '$text\n'},
      ]);
    });

    testWidgets('an autocorrected or swiped word lands whole', (tester) async {
      await pumpEditor(tester);
      await commit(tester, 'teh');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'the \n',
          selection: TextSelection.collapsed(offset: 4),
        ),
      );
      await tester.pump();

      expect(plainText(), 'the \n');
    });

    testWidgets('code keeps the syntax it is typed with', (tester) async {
      await pumpEditor(tester);
      await commit(tester, '```# *a* ');

      expect(plainText(), '# *a* \n');
      expect(lineAttributes(), {'code-block': true});
    });
  });
}

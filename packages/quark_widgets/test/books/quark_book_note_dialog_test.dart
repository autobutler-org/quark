import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Note editor dialog (`QuarkBookNoteDialog`, #4870): shows the excerpt, edits
/// note text, and reports Save and Cancel across narrow and wide viewports.
void main() {
  testBothViewports('lays out cleanly and reports trimmed note on Save', (
    tester,
    size,
  ) async {
    final saved = <String>[];
    var canceled = 0;

    await pumpAt(
      tester,
      QuarkBookNoteDialog(
        excerpt: 'Call me Ishmael. Some years ago.',
        highlightColor: BookHighlightColor.yellow,
        onSave: saved.add,
        onCancel: () => canceled++,
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Add note'), findsOneWidget);
    expect(find.text('Call me Ishmael. Some years ago.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('book_note_field')),
      '  Opening line  ',
    );
    await tester.tap(find.byKey(const ValueKey('book_note_save')));
    await tester.pump();
    expect(saved, ['Opening line']);

    await tester.tap(find.byKey(const ValueKey('book_note_cancel')));
    await tester.pump();
    expect(canceled, 1);
  });

  testWidgets('pre-fills existing note with Edit note title', (tester) async {
    final saved = <String>[];
    await pumpAt(
      tester,
      QuarkBookNoteDialog(
        excerpt: 'A highlighted passage',
        initialNote: 'Existing thought',
        highlightColor: BookHighlightColor.green,
        onSave: saved.add,
        onCancel: () {},
      ),
      brightness: Brightness.light,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Edit note'), findsOneWidget);
    expect(find.text('Existing thought'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('book_note_save')));
    await tester.pump();
    expect(saved, ['Existing thought']);
  });
}

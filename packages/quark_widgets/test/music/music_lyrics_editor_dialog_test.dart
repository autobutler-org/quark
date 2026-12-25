import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Covers [MusicLyricsEditorDialog]: what Save sends and when it is off, the
/// optional Remove button and timing note, the saving and error states, and
/// both viewport widths.
void main() {
  const field = ValueKey('music_lyrics_editor_text');
  const save = ValueKey('music_lyrics_editor_save');
  const cancel = ValueKey('music_lyrics_editor_cancel');
  const remove = ValueKey('music_lyrics_editor_remove');

  bool enabled(WidgetTester tester, Key key) =>
      tester.widget<ButtonStyleButton>(find.byKey(key)).onPressed != null;

  testBothViewports('fits, and saves the text as typed', (tester, size) async {
    final saved = <String>[];
    var cancelled = 0;
    await pumpAt(
      tester,
      MusicLyricsEditorDialog(
        title: 'Add lyrics',
        subtitle: 'Morning on the Harbor',
        onSave: saved.add,
        onCancel: () => cancelled++,
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Add lyrics'), findsOneWidget);
    expect(find.text('Morning on the Harbor'), findsOneWidget);
    expect(find.byKey(remove), findsNothing);
    expect(find.textContaining('times in brackets'), findsNothing);
    // Nothing typed yet, so there is nothing to save.
    expect(enabled(tester, save), isFalse);

    await tester.enterText(find.byKey(field), '   ');
    await tester.pump();
    expect(enabled(tester, save), isFalse);

    await tester.enterText(find.byKey(field), 'Hello\nWorld');
    await tester.pump();
    await tester.tap(find.byKey(save));
    expect(saved, ['Hello\nWorld']);

    await tester.tap(find.byKey(cancel));
    expect(cancelled, 1);
  });

  testWidgets('starts with the lyrics and saves only a change', (tester) async {
    final saved = <String>[];
    var removed = 0;
    await pumpAt(
      tester,
      MusicLyricsEditorDialog(
        initialText: '[00:01.50]Hello',
        hasTiming: true,
        onSave: saved.add,
        onRemove: () => removed++,
        onCancel: () {},
      ),
    );

    expect(find.text('Edit lyrics'), findsOneWidget);
    expect(find.text('[00:01.50]Hello'), findsOneWidget);
    expect(find.textContaining('times in brackets'), findsOneWidget);
    expect(enabled(tester, save), isFalse);

    await tester.enterText(find.byKey(field), '[00:01.50]Hello there');
    await tester.pump();
    await tester.tap(find.byKey(save));
    expect(saved, ['[00:01.50]Hello there']);

    await tester.tap(find.byKey(remove));
    expect(removed, 1);
  });

  testBothViewports('shows the error and turns the buttons off while saving', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      MusicLyricsEditorDialog(
        initialText: 'Hello',
        isSaving: true,
        error: "Couldn't save the lyrics.",
        onSave: (_) {},
        onRemove: () {},
        onCancel: () {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('music_lyrics_editor_error')),
      findsOneWidget,
    );
    expect(find.text("Couldn't save the lyrics."), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    for (final key in [save, cancel, remove]) {
      expect(enabled(tester, key), isFalse);
    }
  });
}

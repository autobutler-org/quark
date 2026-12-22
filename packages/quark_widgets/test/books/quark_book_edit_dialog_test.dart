import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

// cspell:ignore Atuan Earthsea Hainish Tehanu

/// Edit details (#5228): what it starts with and sends back, what the book
/// itself says, the suggestions, and what holds Save.
void main() {
  const own = BookEditValue(title: 'Unknown', authors: ['Le Guin, U.']);
  const value = BookEditValue(
    title: 'The Tombs of Atuan',
    authors: ['Ursula K. Le Guin', 'Gail'],
    series: 'Earthsea',
    seriesNumber: 2,
  );

  Finder key(String name) => find.byKey(ValueKey('book_edit_$name'));

  Widget dialog({
    BookEditValue? from = value,
    BookEditValue says = own,
    List<Object>? log,
    bool saving = false,
    String? error,
    bool cover = false,
    bool chosen = false,
    bool returnsToOwn = false,
  }) => QuarkBookEditDialog(
    value: from,
    own: says,
    knownAuthors: const ['Ursula K. Le Guin', 'Ursula Vernon', 'Frank'],
    knownSeries: const ['Earthsea', 'Hainish Cycle'],
    isSaving: saving,
    error: error,
    coverBuilder: chosen ? (_) => const Text('chosen picture') : null,
    onChangeCover: cover ? () => log?.add('change cover') : null,
    onUseOwnCover: chosen ? () => log?.add('own cover') : null,
    returnsToOwnCover: returnsToOwn,
    onSave: (v) => log?.add(v),
    onUseOwn: () => log?.add('own'),
    onCancel: () => log?.add('cancel'),
  );

  String textOf(WidgetTester tester, String name) =>
      tester.widget<TextField>(key(name)).controller!.text;

  bool canSave(WidgetTester tester) =>
      tester.widget<FilledButton>(key('save')).onPressed != null;

  testBothViewports('shows every field and what the book says of it', (
    tester,
    size,
  ) async {
    await pumpAt(tester, dialog(), size: size);

    expect(textOf(tester, 'title'), 'The Tombs of Atuan');
    expect(textOf(tester, 'authors'), 'Ursula K. Le Guin\nGail');
    expect(textOf(tester, 'series'), 'Earthsea');
    expect(textOf(tester, 'number'), '2');
    expect(find.text('The book says: Unknown'), findsOneWidget);
    expect(find.text('The book says: Le Guin, U.'), findsOneWidget);
    expect(find.text('The book says: nothing'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('sends every field back, tidied', (tester) async {
    final log = <Object>[];
    await pumpAt(tester, dialog(log: log));
    await tester.enterText(key('title'), ' Tehanu ');
    await tester.enterText(key('authors'), 'Ursula K. Le Guin\n\n Gail ');
    await tester.enterText(key('number'), '2,5');
    await tester.pump();
    await tester.ensureVisible(key('save'));
    await tester.tap(key('save'));
    expect(log, [
      const BookEditValue(
        title: 'Tehanu',
        authors: ['Ursula K. Le Guin', 'Gail'],
        series: 'Earthsea',
        seriesNumber: 2.5,
      ),
    ]);
  });

  testWidgets('a book taken out of its series has no number', (tester) async {
    final log = <Object>[];
    await pumpAt(tester, dialog(log: log));
    await tester.enterText(key('series'), '');
    await tester.pump();
    expect(tester.widget<TextField>(key('number')).enabled, isFalse);
    await tester.tap(key('save'));
    final sent = log.single as BookEditValue;
    expect((sent.series, sent.seriesNumber), ('', 0));
  });

  testWidgets('holds Save without a title or with a bad number', (
    tester,
  ) async {
    await pumpAt(tester, dialog());
    expect(canSave(tester), isTrue);
    await tester.enterText(key('title'), ' ');
    await tester.pump();
    expect(find.text('A book needs a title.'), findsOneWidget);
    expect(canSave(tester), isFalse);

    await tester.enterText(key('title'), 'Tehanu');
    await tester.enterText(key('number'), 'two');
    await tester.pump();
    expect(find.text('Use a number, such as 2 or 2.5.'), findsOneWidget);
    expect(canSave(tester), isFalse);
  });

  testWidgets('suggests names the library has for the line being typed', (
    tester,
  ) async {
    await pumpAt(tester, dialog());
    await tester.enterText(key('authors'), 'Ursula K. Le Guin\nursula');
    await tester.enterText(key('series'), 'cyc');
    await tester.pump();

    // Le Guin is an author already, so only Vernon is offered.
    expect(key('authors_suggestion_1'), findsNothing);
    await tester.ensureVisible(key('authors_suggestion_0'));
    await tester.tap(key('authors_suggestion_0'));
    await tester.ensureVisible(key('series_suggestion_0'));
    await tester.tap(key('series_suggestion_0'));
    await tester.pump();
    expect(textOf(tester, 'authors'), 'Ursula K. Le Guin\nUrsula Vernon');
    expect(textOf(tester, 'series'), 'Hainish Cycle');
  });

  testWidgets('offers the book\'s own details only when corrected', (
    tester,
  ) async {
    final log = <Object>[];
    await pumpAt(tester, dialog(log: log));
    await tester.ensureVisible(key('use_own'));
    await tester.tap(key('use_own'));
    await tester.tap(key('cancel'));
    expect(log, ['own', 'cancel']);

    await pumpAt(tester, dialog(says: value));
    expect(key('use_own'), findsNothing);
    expect(find.textContaining('The book says'), findsNothing);
  });

  testBothViewports('shows the chosen cover, and asks for another', (
    tester,
    size,
  ) async {
    final log = <Object>[];
    await pumpAt(
      tester,
      dialog(log: log, cover: true, chosen: true),
      size: size,
    );
    expect(find.text('chosen picture'), findsOneWidget);
    await tester.tap(key('change_cover'));
    await tester.tap(key('use_own_cover'));
    expect(log, ['change cover', 'own cover']);
    expect(key('own_cover_note'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says when the own cover comes back', (tester) async {
    await pumpAt(tester, dialog(cover: true, returnsToOwn: true));
    expect(key('own_cover_note'), findsOneWidget);
    expect(key('use_own_cover'), findsNothing);
  });

  testWidgets('holds the cover still while saving, and leaves it out unasked', (
    tester,
  ) async {
    await pumpAt(tester, dialog(cover: true, chosen: true, saving: true));
    expect(
      tester.widget<OutlinedButton>(key('change_cover')).onPressed,
      isNull,
    );
    expect(key('use_own_cover'), findsNothing);

    await pumpAt(tester, dialog());
    expect(key('cover'), findsNothing);
  });

  testWidgets('waits for the details, then fills in', (tester) async {
    await pumpAt(tester, dialog(from: null));
    expect(key('loading'), findsOneWidget);
    expect(canSave(tester), isFalse);

    await pumpAt(tester, dialog(from: null, error: "Couldn't load it."));
    expect(key('loading'), findsNothing);
    expect(find.text("Couldn't load it."), findsOneWidget);

    await pumpAt(tester, dialog());
    expect(textOf(tester, 'title'), 'The Tombs of Atuan');
  });

  testWidgets('a refused save keeps what was typed', (tester) async {
    await pumpAt(tester, dialog());
    await tester.enterText(key('title'), 'Tehanu');
    await pumpAt(tester, dialog(saving: true));
    expect(canSave(tester), isFalse);
    await pumpAt(tester, dialog(error: "Couldn't save it."));
    expect(textOf(tester, 'title'), 'Tehanu');
    expect(key('error'), findsOneWidget);
    expect(canSave(tester), isTrue);
  });
}

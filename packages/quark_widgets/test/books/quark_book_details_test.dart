import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

// cspell:ignore Atuan Atheneum Tenar Earthsea Garraty

/// About this book (#4896): every field, a book with only a title, a long
/// description that folds, the actions and the links.
void main() {
  final everything = BookDetailsItem(
    id: 'earthsea/tombs.epub',
    title: 'The Tombs of Atuan',
    authors: const ['Ursula K. Le Guin', 'Gail Garraty'],
    series: 'Earthsea',
    seriesNumber: 2,
    description: 'Tenar is taken from her family.\n\nShe becomes a priestess.',
    publisher: 'Atheneum',
    published: '1971',
    language: 'English',
    pageCount: 180,
    size: 1536 * 1024,
    drive: 'Built-in storage',
    folder: 'Books/Earthsea',
    progress: 0.45,
    startedAt: DateTime(2026, 12, 1, 12),
  );

  Widget details(
    BookDetailsItem book, {
    List<String>? log,
    bool expanded = false,
    bool loading = false,
    String? error,
    bool links = false,
    VoidCallback? onEdit,
  }) {
    void add(String what) => log?.add(what);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: QuarkBookDetails(
        book: book,
        loading: loading,
        error: error,
        descriptionExpanded: expanded,
        onToggleDescription: () => add('toggle'),
        onRead: () => add('read'),
        onMarkFinished: () => add('finished'),
        onMarkUnread: () => add('unread'),
        onAddToCollection: () => add('collection'),
        onDownload: () => add('download'),
        onEdit: onEdit,
        onShowInFiles: () => add('files'),
        onAuthor: links ? (a) => add('author $a') : null,
        onSeries: links ? () => add('series') : null,
      ),
    );
  }

  testWidgets('Edit details is there only for someone who can (#5228)', (
    tester,
  ) async {
    const edit = ValueKey('book_details_edit');
    await pumpAt(tester, details(everything));
    expect(find.byKey(edit), findsNothing);

    var edits = 0;
    await pumpAt(tester, details(everything, onEdit: () => edits++));
    await tester.tap(find.byKey(edit));
    expect(edits, 1);
  });

  testBothViewports('a book with every field shows each one', (
    tester,
    size,
  ) async {
    await pumpAt(tester, details(everything), size: size);

    expect(find.text('The Tombs of Atuan'), findsWidgets);
    expect(find.text('Earthsea, book 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_details_author_0')), findsOneWidget);
    expect(find.textContaining('Tenar is taken'), findsOneWidget);
    expect(find.text('Atheneum'), findsOneWidget);
    expect(find.text('1971'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    expect(find.text('180'), findsOneWidget);
    expect(find.text('EPUB book · 1.5 MB'), findsOneWidget);
    expect(find.text('Built-in storage · Books/Earthsea'), findsOneWidget);
    expect(find.text('45% read'), findsOneWidget);
    expect(find.text('Dec 1, 2026'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    for (final key in [
      'book_details_mark_finished',
      'book_details_mark_unread',
      'book_details_add_to_collection',
      'book_details_download',
      'book_details_show_in_files',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
    }
    // A short description does not fold, and no date finished is left out.
    expect(find.byKey(const ValueKey('book_details_more')), findsNothing);
    expect(
      find.byKey(const ValueKey('book_details_finished_on')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a book with only a title leaves every other field out', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      details(const BookDetailsItem(id: 'x.pdf', title: 'Notes', isPdf: true)),
      size: size,
    );

    expect(find.text('Notes'), findsWidgets);
    expect(find.text('Read'), findsOneWidget);
    expect(find.text('PDF document'), findsOneWidget);
    expect(find.text('Not started yet'), findsOneWidget);
    for (final field in [
      'description',
      'publisher',
      'published',
      'language',
      'pages',
      'where',
      'started',
      'finished_on',
      'series',
      'author_0',
      'mark_unread',
    ]) {
      expect(
        find.byKey(ValueKey('book_details_$field')),
        findsNothing,
        reason: field,
      );
    }
    expect(find.text('Publication'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a very long description folds behind More', (
    tester,
    size,
  ) async {
    final long = BookDetailsItem(
      id: 'long.epub',
      title: 'Long',
      description: 'A sentence that goes on. ' * 200,
    );
    final log = <String>[];
    await pumpAt(tester, details(long, log: log), size: size);

    final text = tester.widget<Text>(
      find.byKey(const ValueKey('book_details_description')),
    );
    expect(text.maxLines, QuarkBookDetails.previewLines);
    expect(find.text('More'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('book_details_more')));
    await tester.tap(find.byKey(const ValueKey('book_details_more')));
    expect(log, ['toggle']);

    await pumpAt(tester, details(long, expanded: true), size: size);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('book_details_description')))
          .maxLines,
      isNull,
    );
    expect(find.text('Less'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each action calls back', (tester) async {
    final log = <String>[];
    await pumpAt(tester, details(everything, log: log));
    for (final key in [
      'book_details_read',
      'book_details_mark_finished',
      'book_details_mark_unread',
      'book_details_add_to_collection',
      'book_details_download',
      'book_details_show_in_files',
    ]) {
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.tap(find.byKey(ValueKey(key)));
    }
    expect(log, [
      'read',
      'finished',
      'unread',
      'collection',
      'download',
      'files',
    ]);
  });

  testWidgets('a finished book offers unread and not finished', (tester) async {
    await pumpAt(
      tester,
      details(
        BookDetailsItem(
          id: 'f.epub',
          title: 'Done',
          finished: true,
          finishedAt: DateTime(2026, 11, 3, 12),
        ),
      ),
    );
    expect(find.text('Read'), findsOneWidget);
    expect(find.text('Finished'), findsOneWidget);
    expect(find.text('Nov 3, 2026'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_details_mark_finished')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('book_details_mark_unread')),
      findsOneWidget,
    );
  });

  testWidgets('authors and the series are links only when offered', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(tester, details(everything, log: log, links: true));
    await tester.tap(find.byKey(const ValueKey('book_details_author_1')));
    await tester.tap(find.byKey(const ValueKey('book_details_series')));
    expect(log, ['author Gail Garraty', 'series']);

    await pumpAt(tester, details(everything));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('book_details_series')),
        matching: find.byType(InkWell),
      ),
      findsNothing,
    );
    expect(
      find.byType(InkWell).evaluate().where((e) {
        final key = e.widget.key;
        return key is ValueKey<String> && key.value.startsWith('book_details_');
      }),
      isEmpty,
    );
  });

  testWidgets('loading and error stand where the details go', (tester) async {
    await pumpAt(tester, details(everything, loading: true));
    expect(find.byKey(const ValueKey('book_details_loading')), findsOneWidget);

    await pumpAt(
      tester,
      details(everything, error: "Couldn't load this book's details."),
    );
    expect(find.text("Couldn't load this book's details."), findsOneWidget);
  });

  testWidgets('an audiobook uses listening copy and Audiobook kind', (
    tester,
  ) async {
    await pumpAt(
      tester,
      details(
        const BookDetailsItem(
          id: 'Audiobooks/Dune',
          title: 'Dune',
          isAudiobook: true,
          progress: 0.3,
        ),
      ),
    );
    expect(find.text('Audiobook'), findsOneWidget);
    expect(find.text('30% listened'), findsOneWidget);
    expect(find.text('Your listening'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);

    await pumpAt(
      tester,
      details(
        const BookDetailsItem(
          id: 'Audiobooks/NewBook.m4b',
          title: 'New Book',
          isAudiobook: true,
        ),
      ),
    );
    expect(find.text('Listen'), findsOneWidget);
  });

  test('a series number writes as a whole number when it is one', () {
    expect(
      const BookDetailsItem(
        id: 'a',
        title: 'a',
        series: 'S',
        seriesNumber: 1.5,
      ).seriesLabel,
      'S, book 1.5',
    );
    expect(
      const BookDetailsItem(id: 'a', title: 'a', series: 'S').seriesLabel,
      'S',
    );
  });
}

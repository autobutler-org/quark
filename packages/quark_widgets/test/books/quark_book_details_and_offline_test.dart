import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  // cspell:ignore Atuan Atheneum Tenar Earthsea Garraty

  /// About this book (#4896): every field, a book with only a title, a long
  /// description that folds, the actions and the links.
  group('QuarkBookDetails', () {
    final everything = BookDetailsItem(
      id: 'earthsea/tombs.epub',
      title: 'The Tombs of Atuan',
      authors: const ['Ursula K. Le Guin', 'Gail Garraty'],
      series: 'Earthsea',
      seriesNumber: 2,
      description:
          'Tenar is taken from her family.\n\nShe becomes a priestess.',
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
      expect(
        find.byKey(const ValueKey('book_details_author_0')),
        findsOneWidget,
      );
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
        details(
          const BookDetailsItem(id: 'x.pdf', title: 'Notes', isPdf: true),
        ),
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
      await tester.ensureVisible(
        find.byKey(const ValueKey('book_details_more')),
      );
      await tester.tap(find.byKey(const ValueKey('book_details_more')));
      expect(log, ['toggle']);

      await pumpAt(tester, details(long, expanded: true), size: size);
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('book_details_description')),
            )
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

    testWidgets('a finished book offers unread and not finished', (
      tester,
    ) async {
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
          return key is ValueKey<String> &&
              key.value.startsWith('book_details_');
        }),
        isEmpty,
      );
    });

    testWidgets('loading and error stand where the details go', (tester) async {
      await pumpAt(tester, details(everything, loading: true));
      expect(
        find.byKey(const ValueKey('book_details_loading')),
        findsOneWidget,
      );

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
  });

  // cspell:ignore Atuan Earthsea Hainish Tehanu

  /// Edit details (#5228): what it starts with and sends back, what the book
  /// itself says, the suggestions, and what holds Save.
  group('QuarkBookEditDialog', () {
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

    testWidgets(
      'holds the cover still while saving, and leaves it out unasked',
      (tester) async {
        await pumpAt(tester, dialog(cover: true, chosen: true, saving: true));
        expect(
          tester.widget<OutlinedButton>(key('change_cover')).onPressed,
          isNull,
        );
        expect(key('use_own_cover'), findsNothing);

        await pumpAt(tester, dialog());
        expect(key('cover'), findsNothing);
      },
    );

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
  });

  group('BookOfflineWidgets', () {
    group('BookOfflineBadge', () {
      testBothViewports('renders saved badge with size without overflow', (
        tester,
        size,
      ) async {
        await pumpAt(
          tester,
          const Padding(
            padding: EdgeInsets.all(16),
            child: BookOfflineBadge(
              state: BookOfflineItemState(
                status: BookOfflineStatus.saved,
                bytes: 14800000,
              ),
              showSize: true,
            ),
          ),
          size: size,
        );

        expect(
          find.byKey(const ValueKey('book_offline_badge')),
          findsOneWidget,
        );
        expect(find.textContaining('Saved on this phone'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testBothViewports(
        'renders determinate download progress and failed state',
        (tester, size) async {
          await pumpAt(
            tester,
            const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BookOfflineBadge(
                  state: BookOfflineItemState(
                    status: BookOfflineStatus.downloading,
                    progress: 0.45,
                  ),
                  keyPrefix: 'dl',
                ),
                SizedBox(height: 8),
                BookOfflineBadge(
                  state: BookOfflineItemState(status: BookOfflineStatus.failed),
                  keyPrefix: 'fail',
                ),
                BookOfflineBadge(state: BookOfflineItemState.notSaved),
              ],
            ),
            size: size,
          );

          expect(
            find.byKey(const ValueKey('dl_badge_progress')),
            findsOneWidget,
          );
          expect(find.text('Saving · 45%'), findsOneWidget);
          expect(find.text('Save failed'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('book_offline_badge')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets('invokes onTap callback when tapped', (tester) async {
        var tapped = false;
        await pumpAt(
          tester,
          BookOfflineBadge(
            state: const BookOfflineItemState(status: BookOfflineStatus.saved),
            onTap: () => tapped = true,
          ),
        );

        await tester.tap(find.byKey(const ValueKey('book_offline_badge')));
        expect(tapped, isTrue);
      });
    });

    group('BookOfflineBanner', () {
      testBothViewports('renders offline headline, detail, and retry target', (
        tester,
        size,
      ) async {
        var retried = false;
        await pumpAt(
          tester,
          BookOfflineBanner(
            headline: 'Offline — showing books saved on this phone',
            detail: '2 reading positions will sync when you reconnect.',
            onRetry: () => retried = true,
          ),
          size: size,
        );

        expect(
          find.byKey(const ValueKey('book_offline_banner')),
          findsOneWidget,
        );
        expect(
          find.text('Offline — showing books saved on this phone'),
          findsOneWidget,
        );
        expect(
          find.text('2 reading positions will sync when you reconnect.'),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('book_offline_banner_retry')),
        );
        expect(retried, isTrue);
        expect(tester.takeException(), isNull);
      });
    });

    group('BookOfflineStorageBar', () {
      testBothViewports(
        'shows plain-words storage summary, progress, and remove all',
        (tester, size) async {
          var removedAll = false;
          await pumpAt(
            tester,
            BookOfflineStorageBar(
              bookCount: 2,
              usedBytes: 15 * 1024 * 1024,
              limitBytes: 2 * 1024 * 1024 * 1024,
              summary: '2 books · 15 MB of 2 GB used on this phone',
              onRemoveAll: () => removedAll = true,
            ),
            size: size,
          );

          expect(
            find.byKey(const ValueKey('book_offline_storage_bar')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('book_offline_storage_progress')),
            findsOneWidget,
          );
          expect(
            find.text('2 books · 15 MB of 2 GB used on this phone'),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const ValueKey('book_offline_storage_remove_all')),
          );
          expect(removedAll, isTrue);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'hides Remove all and progress bar when zero books are saved',
        (tester) async {
          await pumpAt(
            tester,
            BookOfflineStorageBar(
              bookCount: 0,
              usedBytes: 0,
              limitBytes: 2 * 1024 * 1024 * 1024,
              onRemoveAll: () {},
            ),
          );

          expect(
            find.byKey(const ValueKey('book_offline_storage_remove_all')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('book_offline_storage_progress')),
            findsNothing,
          );
        },
      );
    });
  });
}

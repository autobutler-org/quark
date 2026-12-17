import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A book's notebook panel (#4871): sheet on phones, side panel on wide
/// screens, filtering across All/Bookmarks/Highlights/Notes, loading/empty/
/// error states, long excerpt truncation without overflow, unanchored marks,
/// inline note editing, removal, and export callbacks.
void main() {
  const sampleEntries = [
    BookNotebookEntry(
      id: 'bm-1',
      kind: BookNotebookEntryKind.bookmark,
      chapterTitle: 'Chapter 1: The Old Sea-dog',
      excerpt: 'The Squire, the Doctor, and the rest of these gentlemen',
      note: 'Re-read this opening.',
      locationLabel: '5%',
    ),
    BookNotebookEntry(
      id: 'hl-1',
      kind: BookNotebookEntryKind.highlight,
      chapterTitle: 'Chapter 1: The Old Sea-dog',
      excerpt: 'Fifteen men on the dead man’s chest',
      color: BookHighlightColor.yellow,
      locationLabel: '12%',
    ),
    BookNotebookEntry(
      id: 'hl-2',
      kind: BookNotebookEntryKind.highlight,
      chapterTitle: 'Chapter 2: Black Dog',
      excerpt: 'He was a pale, tallowy creature.',
      note: 'Key character intro.',
      color: BookHighlightColor.green,
      locationLabel: '24%',
    ),
    BookNotebookEntry(
      id: 'hl-lost',
      kind: BookNotebookEntryKind.highlight,
      chapterTitle: 'Chapter 3: The Black Spot',
      excerpt: 'Passage removed in this edition.',
      color: BookHighlightColor.blue,
      unanchoredLabel: 'not found in this edition',
    ),
  ];

  late List<BookNotebookFilter> filters;
  late List<BookNotebookEntry> selected;
  late List<BookNotebookEntry> removed;
  late List<(BookNotebookEntry, String)> editedNotes;
  late int closed;
  late int copied;
  late int savedToFile;
  late int retried;

  setUp(() {
    filters = [];
    selected = [];
    removed = [];
    editedNotes = [];
    closed = 0;
    copied = 0;
    savedToFile = 0;
    retried = 0;
  });

  Widget buildNotebook({
    bool isOpen = true,
    List<BookNotebookEntry> entries = sampleEntries,
    BookNotebookFilter filter = BookNotebookFilter.all,
    bool isLoading = false,
    bool isSaving = false,
    String? error,
    bool includeExport = true,
  }) => QuarkBookNotebook(
    isOpen: isOpen,
    page: const SizedBox.expand(key: ValueKey('page')),
    entries: entries,
    filter: filter,
    onFilterChanged: filters.add,
    onSelect: selected.add,
    onRemove: removed.add,
    onEditNote: (entry, note) => editedNotes.add((entry, note)),
    onClose: () => closed++,
    onCopyAll: includeExport ? () => copied++ : null,
    onSaveToFile: includeExport ? () => savedToFile++ : null,
    isLoading: isLoading,
    isSaving: isSaving,
    error: error,
    onRetry: () => retried++,
  );

  testBothViewports('renders as a bottom sheet on phones and side panel wide', (
    tester,
    size,
  ) async {
    await pumpAt(tester, buildNotebook(), size: size);
    expect(tester.takeException(), isNull);

    final pageRect = tester.getRect(find.byKey(const ValueKey('page')));
    final panelRect = tester.getRect(
      find.byKey(const ValueKey('book_notebook_panel')),
    );
    if (size == narrowViewport) {
      expect(panelRect.top, greaterThanOrEqualTo(pageRect.bottom - 1));
      expect(panelRect.width, closeTo(size.width, 1));
    } else {
      expect(panelRect.left, greaterThanOrEqualTo(pageRect.right - 1));
      expect(panelRect.width, closeTo(QuarkReaderPanel.sideWidth, 1));
    }
  });

  testBothViewports('filters across All, Bookmarks, Highlights, and Notes', (
    tester,
    size,
  ) async {
    var activeFilter = BookNotebookFilter.all;
    await pumpAt(
      tester,
      StatefulBuilder(
        builder: (context, setState) => QuarkBookNotebook(
          isOpen: true,
          page: const SizedBox.expand(key: ValueKey('page')),
          entries: sampleEntries,
          filter: activeFilter,
          onFilterChanged: (next) {
            filters.add(next);
            setState(() => activeFilter = next);
          },
          onSelect: selected.add,
          onRemove: removed.add,
          onEditNote: (entry, note) => editedNotes.add((entry, note)),
          onClose: () => closed++,
          onCopyAll: () => copied++,
          onSaveToFile: () => savedToFile++,
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);

    // All shows the first chapter and marks (scrolls to verify subsequent rows
    // on compact viewports).
    expect(find.text('Chapter 1: The Old Sea-dog'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_notebook_entry_bm-1')),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('book_notebook_entry_hl-1')),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.byKey(const ValueKey('book_notebook_entry_hl-1')),
      findsOneWidget,
    );

    // Bookmarks shows only bm-1.
    await tester.tap(
      find.byKey(const ValueKey('book_notebook_filter_bookmarks')),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('book_notebook_entry_bm-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('book_notebook_entry_hl-1')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('book_notebook_entry_hl-2')),
      findsNothing,
    );

    // Highlights shows highlights only (no bookmark).
    await tester.tap(
      find.byKey(const ValueKey('book_notebook_filter_highlights')),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('book_notebook_entry_bm-1')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('book_notebook_entry_hl-1')),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('book_notebook_entry_hl-2')),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.byKey(const ValueKey('book_notebook_entry_hl-2')),
      findsOneWidget,
    );

    // Notes shows bm-1 (bookmark with note) and hl-2 (highlight with note),
    // but not hl-1 (highlight without note).
    await tester.tap(find.byKey(const ValueKey('book_notebook_filter_notes')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('book_notebook_entry_bm-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('book_notebook_entry_hl-1')),
      findsNothing,
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('book_notebook_entry_hl-2')),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.byKey(const ValueKey('book_notebook_entry_hl-2')),
      findsOneWidget,
    );

    // Back to All.
    await tester.tap(find.byKey(const ValueKey('book_notebook_filter_all')));
    await tester.pump();
    expect(filters, [
      BookNotebookFilter.bookmarks,
      BookNotebookFilter.highlights,
      BookNotebookFilter.notes,
      BookNotebookFilter.all,
    ]);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows Nothing marked yet when empty and disables export', (
    tester,
    size,
  ) async {
    await pumpAt(tester, buildNotebook(entries: const []), size: size);
    expect(find.byKey(const ValueKey('book_notebook_empty')), findsOneWidget);
    expect(find.text('Nothing marked yet'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('book_notebook_copy_all')));
    await tester.tap(find.byKey(const ValueKey('book_notebook_save_file')));
    await tester.pump();
    expect(copied, 0);
    expect(savedToFile, 0);
  });

  testBothViewports('shows loading and error states cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      buildNotebook(entries: const [], isLoading: true),
      size: size,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Nothing marked yet'), findsNothing);
    expect(tester.takeException(), isNull);

    await pumpAt(
      tester,
      buildNotebook(entries: const [], error: "Couldn't load your notebook."),
      size: size,
    );
    expect(find.text("Couldn't load your notebook."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_notebook_retry')));
    await tester.pump();
    expect(retried, 1);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'truncates a long excerpt without overflowing on narrow or wide screens',
    (tester, size) async {
      final longEntry = BookNotebookEntry(
        id: 'long-1',
        kind: BookNotebookEntryKind.highlight,
        chapterTitle: 'Chapter with a remarkably long heading ' * 4,
        excerpt: 'A very long passage of prose from the book. ' * 25,
        note: 'A detailed reader reflection that wraps across lines. ' * 10,
        color: BookHighlightColor.pink,
        locationLabel: '64%',
      );
      await pumpAt(tester, buildNotebook(entries: [longEntry]), size: size);
      expect(tester.takeException(), isNull);

      final excerptWidget = tester.widget<Text>(
        find.text(longEntry.excerpt.trim()),
      );
      expect(excerptWidget.maxLines, 3);
      expect(excerptWidget.overflow, TextOverflow.ellipsis);
    },
  );

  testWidgets(
    'tapping an anchored row calls onSelect, while unanchored marks do not',
    (tester) async {
      await pumpAt(tester, buildNotebook(), size: wideViewport);

      await tester.tap(find.byKey(const ValueKey('book_notebook_entry_hl-1')));
      await tester.pump();
      expect(selected.map((e) => e.id), ['hl-1']);

      final lostFinder = find.byKey(
        const ValueKey('book_notebook_entry_hl-lost'),
      );
      await tester.scrollUntilVisible(
        lostFinder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('not found in this edition'), findsOneWidget);
      await tester.tap(lostFinder);
      await tester.pump();
      // Still only hl-1 — tapping an unanchored mark must not jump.
      expect(selected.map((e) => e.id), ['hl-1']);
    },
  );

  testWidgets('edits a note in place and supports cancel and save', (
    tester,
  ) async {
    await pumpAt(tester, buildNotebook(), size: wideViewport);

    // Open inline editor on bm-1 and cancel.
    await tester.tap(find.byKey(const ValueKey('book_notebook_edit_bm-1')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('book_notebook_note_field_bm-1')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('book_notebook_note_field_bm-1')),
      'Discarded edit',
    );
    await tester.tap(
      find.byKey(const ValueKey('book_notebook_note_cancel_bm-1')),
    );
    await tester.pump();
    expect(editedNotes, isEmpty);
    expect(
      find.byKey(const ValueKey('book_notebook_note_field_bm-1')),
      findsNothing,
    );

    // Open inline editor on hl-1 (currently no note) and save a new note.
    await tester.tap(find.byKey(const ValueKey('book_notebook_edit_hl-1')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('book_notebook_note_field_hl-1')),
      '  Shanty chorus  ',
    );
    await tester.tap(
      find.byKey(const ValueKey('book_notebook_note_save_hl-1')),
    );
    await tester.pump();
    expect(editedNotes, hasLength(1));
    expect(editedNotes.single.$1.id, 'hl-1');
    expect(editedNotes.single.$2, 'Shanty chorus');
    expect(
      find.byKey(const ValueKey('book_notebook_note_field_hl-1')),
      findsNothing,
    );
  });

  testWidgets('remove, export, and close callbacks fire once each', (
    tester,
  ) async {
    await pumpAt(tester, buildNotebook(), size: wideViewport);

    await tester.tap(find.byKey(const ValueKey('book_notebook_remove_hl-1')));
    await tester.tap(find.byKey(const ValueKey('book_notebook_copy_all')));
    await tester.tap(find.byKey(const ValueKey('book_notebook_save_file')));
    await tester.tap(find.byKey(const ValueKey('book_notebook_close')));
    await tester.pump();

    expect(removed.map((e) => e.id), ['hl-1']);
    expect(copied, 1);
    expect(savedToFile, 1);
    expect(closed, 1);
  });

  testWidgets('every icon-only button carries a tooltip', (tester) async {
    await pumpAt(tester, buildNotebook(), size: wideViewport);
    for (final button in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(button.tooltip, isNotNull);
    }
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: renders cleanly from QuarkTokens', (tester) async {
      await pumpAt(
        tester,
        buildNotebook(),
        size: wideViewport,
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
      final material = tester.widget<Material>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('book_notebook_entry_bm-1')),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, tokens.sidebar);
    });
  }
}

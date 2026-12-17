import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/book_notebook_export.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart'
    show maxFileNameBytes;
import 'package:quark_widgets/quark_widgets.dart';

/// Pure unit tests for the book notebook Markdown export builder (#4871).
void main() {
  group('bookNotebookFileName', () {
    test('formats <book title> - notes.md', () {
      expect(
        bookNotebookFileName('Treasure Island'),
        'Treasure Island - notes.md',
      );
    });

    test('strips slashes and reserved filename characters', () {
      expect(
        bookNotebookFileName('Part 1 / Part 2: "The Map"?'),
        'Part 1 Part 2 The Map - notes.md',
      );
    });

    test('falls back to Book when the title has no usable characters', () {
      expect(bookNotebookFileName('   / ... '), 'Book - notes.md');
    });

    test(
      'clamps overlong multi-byte titles within the filesystem byte cap',
      () {
        final name = bookNotebookFileName('é' * 200);
        expect(name.endsWith(' - notes.md'), isTrue);
        expect(utf8.encode(name).length, lessThanOrEqualTo(maxFileNameBytes));
      },
    );
  });

  group('buildBookNotebookMarkdown', () {
    test('formats title, authors, multiple chapters, a highlight with no note, '
        'and a bookmark with a note', () {
      final markdown = buildBookNotebookMarkdown(
        title: 'Treasure Island',
        authors: const ['Robert Louis Stevenson'],
        entries: const [
          BookNotebookEntry(
            id: 'b1',
            kind: BookNotebookEntryKind.bookmark,
            chapterTitle: 'Chapter 1: The Old Sea-dog',
            excerpt: 'The Squire, the Doctor, and the rest…',
            note: 'Great opening voice.',
            locationLabel: '5%',
          ),
          BookNotebookEntry(
            id: 'h1',
            kind: BookNotebookEntryKind.highlight,
            chapterTitle: 'Chapter 1: The Old Sea-dog',
            excerpt: 'Fifteen men on the dead man’s chest',
            color: BookHighlightColor.yellow,
            locationLabel: '12%',
          ),
          BookNotebookEntry(
            id: 'h2',
            kind: BookNotebookEntryKind.highlight,
            chapterTitle: 'Chapter 2: Black Dog Appears',
            excerpt: 'Line one of passage\n\nLine two of passage',
            note: 'Notice the sudden shift in tone.\nFollow up in chapter 3.',
            color: BookHighlightColor.green,
            locationLabel: '28%',
          ),
        ],
      );

      expect(
        markdown,
        '# Treasure Island\n'
        '\n'
        'By Robert Louis Stevenson\n'
        '\n'
        '## Chapter 1: The Old Sea-dog\n'
        '\n'
        '**Bookmark** · 5%\n'
        '\n'
        '> The Squire, the Doctor, and the rest…\n'
        '\n'
        'Great opening voice.\n'
        '\n'
        '> Fifteen men on the dead man’s chest\n'
        '\n'
        '*Yellow highlight* · 12%\n'
        '\n'
        '## Chapter 2: Black Dog Appears\n'
        '\n'
        '> Line one of passage\n'
        '>\n'
        '> Line two of passage\n'
        '\n'
        '*Green highlight* · 28%\n'
        '\n'
        'Notice the sudden shift in tone.\n'
        'Follow up in chapter 3.\n',
      );
    });

    test('omits author line when no authors are given and joins multiple', () {
      final noAuthor = buildBookNotebookMarkdown(
        title: 'Anonymous Tales',
        entries: const [],
      );
      expect(noAuthor, '# Anonymous Tales\n');

      final multiAuthor = buildBookNotebookMarkdown(
        title: 'Good Omens',
        authors: const ['Terry Pratchett', '  ', 'Neil Gaiman'],
        entries: const [],
      );
      expect(multiAuthor, '# Good Omens\n\nBy Terry Pratchett, Neil Gaiman\n');
    });

    test('handles unanchored marks, empty excerpts, blank chapter titles, and '
        'multiline titles cleanly', () {
      final markdown = buildBookNotebookMarkdown(
        title: 'Dune\nRevised Edition',
        entries: const [
          BookNotebookEntry(
            id: 'b1',
            kind: BookNotebookEntryKind.bookmark,
            chapterTitle: '',
            note: 'Check map here.',
          ),
          BookNotebookEntry(
            id: 'h1',
            kind: BookNotebookEntryKind.highlight,
            chapterTitle: 'Book One\nDesert Planet',
            excerpt: 'Fear is the mind-killer.',
            color: BookHighlightColor.blue,
            unanchoredLabel: 'not found in this edition',
          ),
        ],
      );

      expect(
        markdown,
        '# Dune Revised Edition\n'
        '\n'
        '## Marks\n'
        '\n'
        '**Bookmark**\n'
        '\n'
        'Check map here.\n'
        '\n'
        '## Book One Desert Planet\n'
        '\n'
        '> Fear is the mind-killer.\n'
        '\n'
        '*Blue highlight* · *not found in this edition*\n',
      );
    });
  });
}

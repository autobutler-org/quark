import 'dart:convert';

import 'package:quark/utils/file_browser_dialog_utils.dart'
    show maxFileNameBytes;
import 'package:quark_widgets/quark_widgets.dart';

const _notesSuffix = ' - notes.md';
final _invalidFileNameChars = RegExp(r'[/\\:\*\?"<>|\x00-\x1f]');
final _whitespace = RegExp(r'\s+');
final _leadingTrailingDots = RegExp(r'^\.+|\.+$');
final _lineBreak = RegExp(r'\r\n|\r|\n');

/// Builds the exported Markdown filename `<book title> - notes.md` (#4871).
///
/// Strips path separators and filesystem-reserved characters so the file can be
/// written safely on any drive, falls back to `Book` when [bookTitle] is blank,
/// and keeps the UTF-8 byte length within [maxFileNameBytes].
String bookNotebookFileName(String bookTitle) {
  final cleaned = bookTitle
      .replaceAll(_invalidFileNameChars, ' ')
      .replaceAll(_whitespace, ' ')
      .trim()
      .replaceAll(_leadingTrailingDots, '')
      .trim();
  final base = cleaned.isEmpty ? 'Book' : cleaned;
  final suffixBytes = utf8.encode(_notesSuffix).length;
  final maxBaseBytes = maxFileNameBytes - suffixBytes;
  return '${_truncateUtf8(base, maxBaseBytes)}$_notesSuffix';
}

/// Builds the Markdown export of a book's notebook (#4871).
///
/// Writes the book's [title] and [authors] at the top, followed by each mark in
/// [entries] grouped under its chapter heading in the given reading order, with
/// its highlight color or bookmark label, location (or unanchored notice),
/// quoted excerpt, and reader note.
String buildBookNotebookMarkdown({
  required String title,
  List<String> authors = const [],
  required List<BookNotebookEntry> entries,
}) {
  final buffer = StringBuffer();
  final headingTitle = _singleLine(title);
  buffer.writeln('# ${headingTitle.isEmpty ? 'Untitled book' : headingTitle}');

  final cleanAuthors = [
    for (final author in authors)
      if (_singleLine(author) case final name when name.isNotEmpty) name,
  ];
  if (cleanAuthors.isNotEmpty) {
    buffer.writeln();
    buffer.writeln('By ${cleanAuthors.join(', ')}');
  }

  String? lastChapter;
  for (final entry in entries) {
    final chapter = _singleLine(entry.chapterTitle);
    final chapterHeading = chapter.isEmpty ? 'Marks' : chapter;
    if (chapterHeading != lastChapter) {
      buffer.writeln();
      buffer.writeln('## $chapterHeading');
      lastChapter = chapterHeading;
    }

    final excerpt = entry.excerpt.trim();
    final note = entry.note.trim();
    final metaParts = <String>[
      if (entry.kind == BookNotebookEntryKind.bookmark)
        '**Bookmark**'
      else
        '*${entry.color?.label ?? 'Highlight'} highlight*',
      if (entry.locationLabel != null &&
          _singleLine(entry.locationLabel!).isNotEmpty)
        _singleLine(entry.locationLabel!),
      if (entry.isUnanchored) '*${_singleLine(entry.unanchoredLabel!)}*',
    ];

    buffer.writeln();
    if (entry.kind == BookNotebookEntryKind.bookmark) {
      buffer.writeln(metaParts.join(' · '));
      if (excerpt.isNotEmpty) {
        buffer.writeln();
        _writeBlockquote(buffer, excerpt);
      }
    } else {
      if (excerpt.isNotEmpty) {
        _writeBlockquote(buffer, excerpt);
        buffer.writeln();
      }
      buffer.writeln(metaParts.join(' · '));
    }

    if (note.isNotEmpty) {
      buffer.writeln();
      buffer.writeln(_normalizeNewlines(note));
    }
  }

  return buffer.toString();
}

String _singleLine(String value) =>
    value.replaceAll(_lineBreak, ' ').replaceAll(_whitespace, ' ').trim();

String _normalizeNewlines(String value) => value.replaceAll(_lineBreak, '\n');

void _writeBlockquote(StringBuffer buffer, String text) {
  for (final line in _normalizeNewlines(text).split('\n')) {
    if (line.isEmpty) {
      buffer.writeln('>');
    } else {
      buffer.writeln('> $line');
    }
  }
}

String _truncateUtf8(String text, int maxBytes) {
  if (utf8.encode(text).length <= maxBytes) return text;
  final out = StringBuffer();
  var used = 0;
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    final size = utf8.encode(ch).length;
    if (used + size > maxBytes) break;
    out.write(ch);
    used += size;
  }
  return out.toString().trimRight();
}

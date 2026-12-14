import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/quark_document_text.dart';
import 'package:quark_slides/quark_slides.dart';

/// The text a version comparison diffs for the Quark's own formats (#4715).
void main() {
  List<int> json(Object value) => utf8.encode(jsonEncode(value));

  test('a .qdoc reads as its text, a paragraph a line', () {
    final bytes = json({
      'ops': [
        {'insert': 'Title'},
        {
          'insert': '\n',
          'attributes': {'header': 1},
        },
        {'insert': 'Body text\n'},
      ],
    });

    expect(quarkDocumentText(FileKind.qdoc, bytes), 'Title\nBody text\n');
  });

  test('a .qsheet reads as a line per tab and per row, trimmed', () {
    final bytes = json({
      'tabs': [
        {
          'name': 'Budget',
          'data': {
            'rows': [
              ['Item', 'Cost', ''],
              ['Rent', '900', ''],
              ['', '', ''],
            ],
          },
        },
        {
          'name': 'Notes',
          'data': {
            'rows': [
              ['', 'b'],
            ],
          },
        },
      ],
    });

    expect(
      quarkDocumentText(FileKind.qsheet, bytes),
      'Sheet: Budget\nItem | Cost\nRent | 900\nSheet: Notes\n | b',
    );
  });

  test('a .qslide reads as each slide\'s text and notes', () {
    final deck = Presentation(
      title: 'Deck',
      slides: [
        Slide(
          id: 's1',
          notes: 'Say hello',
          elements: [
            TextBox(
              id: 't1',
              frame: ElementFrame(x: 0, y: 0, width: 10, height: 10),
              paragraphs: [
                TextParagraph([TextRun('Hello')]),
              ],
            ),
          ],
        ),
        Slide(id: 's2'),
      ],
    );
    final bytes = utf8.encode(QslideCodec.encode(deck));

    expect(
      quarkDocumentText(FileKind.qslide, bytes),
      'Slide 1\nHello\nNotes: Say hello\nSlide 2',
    );
  });

  test('empty bytes read as no text', () {
    expect(quarkDocumentText(FileKind.qdoc, const []), '');
    expect(quarkDocumentText(FileKind.qsheet, const []), '');
  });

  test('any other kind is not a Quark document', () {
    expect(quarkDocumentText(FileKind.text, utf8.encode('hi')), isNull);
  });

  test('bytes that are not a document throw', () {
    expect(
      () => quarkDocumentText(FileKind.qdoc, utf8.encode('{nope')),
      throwsFormatException,
    );
  });
}

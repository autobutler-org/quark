import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/quark_document_text.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart' show QuarkDocument;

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

  // #4738: an office document the Quark read compares as text too.
  test('a word-processing document reads as a line per block', () {
    final document = QuarkDocument.parse(
      '{"type":"meta","version":1,"format":"docx"}\n'
      '{"type":"heading","level":1,"runs":[{"text":"Plan"}]}\n'
      '{"type":"paragraph","runs":[{"text":"Rent "},{"text":"rises","bold":true}]}\n'
      '{"type":"listItem","ordered":true,"level":0,"marker":"1.","runs":[{"text":"Pay"}]}\n'
      '{"type":"table","rows":[{"cells":[{"colSpan":1,"rowSpan":1,"blocks":[{"type":"paragraph","runs":[{"text":"A"}]}]},'
      '{"colSpan":1,"rowSpan":1,"blocks":[{"type":"paragraph","runs":[{"text":"B"}]}]}]}]}\n'
      '{"type":"image","part":"word/media/a.png","alt":"Chart"}\n'
      '{"type":"pageBreak"}\n'
      '{"type":"end","truncated":false,"words":5,"characters":20,"paragraphs":3}\n',
    );

    expect(
      documentText(document),
      'Plan\nRent rises\n1. Pay\nA | B\n[Image: Chart]',
    );
  });

  test('a presentation reads as a .qslide does', () {
    final presentation = Presentation(
      title: 'Talk',
      slides: [Slide(id: 's1', notes: 'Smile')],
    );

    expect(presentationText(presentation), 'Slide 1\nNotes: Smile');
  });
}

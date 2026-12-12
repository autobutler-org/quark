import 'package:flutter_test/flutter_test.dart';
import 'package:quark_slides/quark_slides.dart';

// cspell:words Lato

Matcher throwsFormatAt(String path) =>
    throwsA(isA<QslideFormatException>().having((e) => e.path, 'path', path));

void main() {
  const regular = DeckFont(
    family: 'Lato',
    source: 'Talk_media/Lato-Regular.ttf',
  );
  const boldItalic = DeckFont(
    family: 'Lato',
    bold: true,
    italic: true,
    source: 'Talk_media/Lato-BoldItalic.ttf',
  );

  test('a deck font round-trips through .qslide', () {
    final deck = Presentation(
      title: 'Talk',
      fonts: const [regular, boldItalic],
      slides: [Slide(id: 's1')],
    );
    final read = QslideCodec.decode(QslideCodec.encode(deck));
    expect(read.fonts, [regular, boldItalic]);
    expect(read, deck);
  });

  test('fonts sit after the size and leave false styles out', () {
    final text = QslideCodec.encode(
      Presentation(fonts: const [regular, boldItalic]),
    );
    expect(
      text.indexOf('"fonts"'),
      allOf(
        greaterThan(text.indexOf('"size"')),
        lessThan(text.indexOf('"slides"')),
      ),
    );
    expect(QslideCodec.toJson(Presentation(fonts: const [regular]))['fonts'], [
      {'family': 'Lato', 'source': 'Talk_media/Lato-Regular.ttf'},
    ]);
  });

  test('a deck without fonts writes no fonts field', () {
    expect(QslideCodec.toJson(Presentation()).containsKey('fonts'), isFalse);
  });

  // A PowerPoint import writes version 1 with fonts; migrating keeps them.
  test('a version 1 import reads its fonts', () {
    final deck = QslideCodec.fromJson({
      'schemaVersion': 1,
      'title': 'Talk',
      'size': {'width': 1920, 'height': 1080},
      'fonts': [
        {'family': 'Lato', 'bold': true, 'source': 'Talk_media/Lato-Bold.ttf'},
      ],
      'slides': [
        {'id': 's1', 'elements': <Object?>[]},
      ],
    });
    expect(deck.fonts, const [
      DeckFont(family: 'Lato', bold: true, source: 'Talk_media/Lato-Bold.ttf'),
    ]);
  });

  test('a font without a family or source is refused', () {
    expect(
      () => QslideCodec.fromJson({
        'schemaVersion': 6,
        'fonts': [
          {'source': 'a.ttf'},
        ],
      }),
      throwsFormatAt(r'$.fonts[0].family'),
    );
    expect(
      () => QslideCodec.fromJson({
        'schemaVersion': 6,
        'fonts': [
          {'family': 'Lato'},
        ],
      }),
      throwsFormatAt(r'$.fonts[0].source'),
    );
  });
}

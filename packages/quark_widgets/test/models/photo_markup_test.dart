import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const size = Size(200, 100);

  test('toJson is the mark POST /photos/edit/markup takes', () {
    const mark = PhotoMarkupMark(
      tool: PhotoMarkupTool.highlighter,
      points: [Offset(0.1, 0.2), Offset(0.3, 0.4)],
      color: Color(0xFFFF8000),
      width: 0.01,
    );
    expect(mark.toJson(), {
      'tool': 'highlighter',
      'points': [
        {'x': 0.1, 'y': 0.2},
        {'x': 0.3, 'y': 0.4},
      ],
      'color': {'r': 255, 'g': 128, 'b': 0},
      'width': 0.01,
    });
  });

  test('fromJson reads back what toJson writes', () {
    for (final mark in [
      const PhotoMarkupMark(
        tool: PhotoMarkupTool.arrow,
        points: [Offset(0.1, 0.2), Offset(0.9, 0.8)],
        color: Color(0xFF1E88E5),
        width: 0.02,
      ),
      PhotoMarkupMark(
        tool: PhotoMarkupTool.pen,
        points: const [Offset(0.5, 0.5)],
        color: PhotoMarkupMark.palette.first,
      ),
      const PhotoMarkupMark(
        tool: PhotoMarkupTool.highlighter,
        points: [Offset(0.1, 0.2), Offset(0.3, 0.4)],
        color: Color(0xFFFFB300),
        pressures: [0.25, 1],
      ),
    ]) {
      expect(PhotoMarkupMark.fromJson(mark.toJson()), mark);
    }
    // Whole numbers come back from Go's JSON without a decimal point.
    final mark = PhotoMarkupMark.fromJson({
      'tool': 'rectangle',
      'points': [
        {'x': 0, 'y': 0},
        {'x': 1, 'y': 1},
      ],
      'color': {'r': 0, 'g': 0, 'b': 0},
      'width': 0.01,
    });
    expect(mark.points, const [Offset.zero, Offset(1, 1)]);
    expect(mark.color, const Color(0xFF000000));
  });

  test('fromJson refuses what is not a mark', () {
    for (final json in <Map<String, dynamic>>[
      {'tool': 'eraser', 'points': [], 'color': {}, 'width': 0.01},
      {'tool': 'spray', 'points': [], 'color': {}, 'width': 0.01},
      {
        'tool': 'pen',
        'points': [
          {'x': 'a'},
        ],
        'color': {},
        'width': 0.01,
      },
      {'tool': 'pen', 'points': [], 'color': {}},
      {
        'tool': 'pen',
        'points': [
          {'x': 0.5, 'y': 0.5},
        ],
        'color': {},
        'width': 0.01,
        'pressures': [0.5, 1],
      },
      {
        'tool': 'arrow',
        'points': [
          {'x': 0, 'y': 0},
          {'x': 1, 'y': 1},
        ],
        'color': {},
        'width': 0.01,
        'pressures': [1, 1],
      },
    ]) {
      expect(() => PhotoMarkupMark.fromJson(json), throwsFormatException);
    }
  });

  test('toJson sends the pressures of a mark drawn with them', () {
    const mark = PhotoMarkupMark(
      tool: PhotoMarkupTool.pen,
      points: [Offset(0.1, 0.2), Offset(0.3, 0.4)],
      color: Color(0xFFFF8000),
      width: 0.01,
      pressures: [0.25, 1],
    );
    expect(mark.toJson()['pressures'], [0.25, 1]);
    expect(
      mark,
      isNot(
        const PhotoMarkupMark(
          tool: PhotoMarkupTool.pen,
          points: [Offset(0.1, 0.2), Offset(0.3, 0.4)],
          color: Color(0xFFFF8000),
          width: 0.01,
        ),
      ),
    );
  });

  test('a text mark writes the JSON the Quark reads back the same', () {
    // internal/photos' TestMarkupTextMarkRoundTrips decodes this same file
    // into photos.MarkupMark and encodes it back.
    final fixture = jsonDecode(
      File('test/fixtures/photo_markup_text_mark.json').readAsStringSync(),
    );
    const mark = PhotoMarkupMark(
      tool: PhotoMarkupTool.text,
      points: [Offset(0.25, 0.5)],
      color: Color(0xFFE53935),
      text: 'Front door\nBack gate',
      size: 0.04,
    );
    expect(mark.toJson(), fixture);
    expect(mark.toJson(), isNot(contains('width')));
    // A text mark kept on a photo reopens as it was (#4644).
    expect(PhotoMarkupMark.fromJson(fixture as Map<String, dynamic>), mark);
    expect(
      () => PhotoMarkupMark.fromJson({...fixture, 'text': null}),
      throwsFormatException,
    );
  });

  test('canDraw takes what Go Regular draws and a newline only', () {
    for (final c in ['A', 'é', 'Ж', 'Ω', '€', ' ', '\n']) {
      expect(PhotoMarkupMark.canDraw(c.runes.single), isTrue, reason: c);
    }
    for (final c in ['🙂', '中', '\t', '\r', '\u0000']) {
      expect(PhotoMarkupMark.canDraw(c.runes.single), isFalse, reason: c);
    }
  });

  test('cleanText keeps only what a text box holds', () {
    expect(PhotoMarkupMark.cleanText('Hi 🙂 there'), 'Hi  there');
    expect(PhotoMarkupMark.cleanText('a\r\nb\rc\td'), 'a\nb\nc d');
    expect(
      '\n'.allMatches(PhotoMarkupMark.cleanText('a\n' * 30)).length + 1,
      PhotoMarkupMark.maxTextLines,
    );
    expect(
      PhotoMarkupMark.cleanText('x' * 600).length,
      PhotoMarkupMark.maxTextRunes,
    );
    expect(PhotoMarkupMark.saysSomething(' \n '), isFalse);
    expect(PhotoMarkupMark.saysSomething(' a '), isTrue);
  });

  test('a text box spans its longest line and a line height a line', () {
    const mark = PhotoMarkupMark(
      tool: PhotoMarkupTool.text,
      points: [Offset(0.25, 0.5)],
      color: Color(0xFF000000),
      text: 'Hi\nYo!',
      size: 0.05,
    );
    // An em of 0.05 × 200 = 10 pixels.
    final box = mark.textRect(size);
    expect(box.topLeft, const Offset(50, 50));
    expect(box.height, closeTo(2 * PhotoMarkupMark.textLineHeight * 10, 1e-9));
    expect(box.width, greaterThan(15));
    expect(box.width, lessThan(40));
    expect(mark.strokes(size), isEmpty);
    expect(mark.touches(box.center, size), isTrue);
    expect(mark.touches(box.topLeft - const Offset(3, 3), size), isFalse);
    expect(
      mark.touches(box.topLeft - const Offset(3, 3), size, reach: 5),
      isTrue,
    );
  });

  test('copyWith moves a text box or changes what it says', () {
    const mark = PhotoMarkupMark(
      tool: PhotoMarkupTool.text,
      points: [Offset(0.1, 0.1)],
      color: Color(0xFF000000),
      text: 'a',
      size: 0.05,
    );
    final moved = mark.copyWith(points: const [Offset(0.4, 0.6)]);
    expect(moved.points, const [Offset(0.4, 0.6)]);
    expect(moved.text, 'a');
    expect(moved.size, 0.05);
    expect(mark.copyWith(text: 'b').text, 'b');
    expect(mark.copyWith(text: 'b'), isNot(mark));
  });

  test('an arrow is its shaft and two head lines from the tip', () {
    const arrow = PhotoMarkupMark(
      tool: PhotoMarkupTool.arrow,
      points: [Offset(0.1, 0.5), Offset(0.9, 0.5)],
      color: Color(0xFFFF0000),
      width: 0.01,
    );
    final lines = arrow.strokes(size);
    expect(lines, hasLength(3));
    expect(lines[0], [const Offset(20, 50), const Offset(180, 50)]);
    // Four widths of 2 pixels, at 30° off the shaft: as the Quark draws it.
    for (final arm in lines.skip(1)) {
      expect(arm.first, const Offset(180, 50));
      expect((arm.last - arm.first).distance, closeTo(8, 1e-6));
      expect(arm.last.dx, closeTo(180 - 8 * 0.866, 1e-3));
    }
  });

  test('rectangle and ellipse are closed outlines', () {
    for (final tool in [PhotoMarkupTool.rectangle, PhotoMarkupTool.ellipse]) {
      final mark = PhotoMarkupMark(
        tool: tool,
        points: const [Offset(0.2, 0.2), Offset(0.8, 0.8)],
        color: const Color(0xFF000000),
      );
      final [line] = mark.strokes(size);
      expect(line.first.dx, closeTo(line.last.dx, 1e-9));
      expect(line.first.dy, closeTo(line.last.dy, 1e-9));
    }
  });

  test('touches reaches the line plus half its width', () {
    const pen = PhotoMarkupMark(
      tool: PhotoMarkupTool.pen,
      points: [Offset(0.1, 0.5), Offset(0.9, 0.5)],
      color: Color(0xFF000000),
      width: 0.02,
    );
    // Half of 4 pixels wide.
    expect(pen.touches(const Offset(100, 52), size), isTrue);
    expect(pen.touches(const Offset(100, 56), size), isFalse);
    expect(pen.touches(const Offset(100, 56), size, reach: 5), isTrue);
    // An outline does not cover its middle.
    const box = PhotoMarkupMark(
      tool: PhotoMarkupTool.rectangle,
      points: [Offset(0.2, 0.2), Offset(0.8, 0.8)],
      color: Color(0xFF000000),
    );
    expect(box.touches(const Offset(100, 50), size), isFalse);
    expect(box.touches(const Offset(40, 50), size), isTrue);
  });

  test('marks with the same values are equal', () {
    PhotoMarkupMark make() => const PhotoMarkupMark(
      tool: PhotoMarkupTool.pen,
      points: [Offset(0.5, 0.5)],
      color: Color(0xFF000000),
    );
    expect(make(), make());
    expect(make().hashCode, make().hashCode);
  });

  test('signature and eraser draw no mark of their own, only the eraser '
      'takes no color, and only pen and highlighter trace', () {
    expect(PhotoMarkupTool.values.where((t) => !t.draws), [
      PhotoMarkupTool.signature,
      PhotoMarkupTool.eraser,
    ]);
    expect(PhotoMarkupTool.values.where((t) => !t.colors), [
      PhotoMarkupTool.eraser,
    ]);
    expect(PhotoMarkupTool.values.where((t) => t.traces), [
      PhotoMarkupTool.pen,
      PhotoMarkupTool.highlighter,
    ]);
  });
}

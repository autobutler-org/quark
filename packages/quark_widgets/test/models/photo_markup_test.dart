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

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// What a drag on the markup editor's photo does (#4196): draw a mark of one
/// kind, place the saved signature (#4642), or erase the marks it touches.
enum PhotoMarkupTool {
  /// An opaque freehand line.
  pen('Pen'),

  /// A see-through freehand line, at [PhotoMarkupMark.highlighterOpacity].
  highlighter('Highlighter'),

  /// A straight line with a head at the end the drag finished.
  arrow('Arrow'),

  /// The outline of the rectangle the drag spans.
  rectangle('Rectangle'),

  /// The outline of the ellipse filling the rectangle the drag spans.
  ellipse('Ellipse'),

  /// Places the saved `PhotoMarkupSignature`: a tap puts it there, a drag
  /// sizes it. It adds pen marks rather than a mark of its own.
  signature('Signature'),

  /// Removes each whole mark the drag or tap touches. It draws nothing.
  eraser('Eraser');

  const PhotoMarkupTool(this.label);

  /// The tool's name in the editor.
  final String label;

  /// Whether the tool draws a mark of its own kind, in the width the editor
  /// picks, which every tool but [signature] and [eraser] does.
  bool get draws => this != signature && this != eraser;

  /// Whether the tool's marks take the editor's color, which every tool but
  /// [eraser] does.
  bool get colors => this != eraser;

  /// Whether a mark of this tool follows the drag's whole path, rather than
  /// spanning from where it started to where it ended.
  bool get traces => this == pen || this == highlighter;
}

/// One mark on a photo in the markup editor (#4196): what drew it, its
/// points in fractions of the upright photo, its color, its width, and, for
/// a pen or a highlighter drawn with a stylus, how hard it pressed at each
/// point (#4643).
///
/// Its JSON is the mark `POST /photos/edit/markup` takes, which the Quark
/// renders at full size with the same geometry [PhotoMarkupPainter] draws:
/// round caps and joins, an arrow's head [arrowHeadAngle] off the shaft and
/// [arrowHeadScale] widths long, and a highlighter at [highlighterOpacity].
@immutable
class PhotoMarkupMark {
  /// Creates a mark.
  const PhotoMarkupMark({
    required this.tool,
    required this.points,
    required this.color,
    this.width = defaultWidth,
    this.pressures,
  }) : assert(
         tool != PhotoMarkupTool.signature && tool != PhotoMarkupTool.eraser,
         'only a drawing tool makes a mark',
       ),
       assert(
         pressures == null ||
             tool == PhotoMarkupTool.pen ||
             tool == PhotoMarkupTool.highlighter,
         'only a pen or a highlighter is drawn with pressure',
       );

  /// How many marks one edit holds, as the Quark accepts.
  static const maxMarks = 128;

  /// How many points one pen or highlighter mark holds, as the Quark
  /// accepts.
  static const maxPoints = 2048;

  /// The narrowest line, as a fraction of the photo's long side.
  static const minWidth = 0.002;

  /// The widest line the editor offers, as a fraction of the photo's long
  /// side.
  static const maxWidth = 0.05;

  /// The width a new editor starts with.
  static const defaultWidth = 0.008;

  /// How much of a highlighter's color covers the photo. Go's
  /// `photomarkuputil.HighlighterOpacity` is the same.
  static const highlighterOpacity = 0.4;

  /// The angle, in radians, between an arrow's shaft and each line of its
  /// head (30°). Go's `photomarkuputil` uses the same number.
  static const arrowHeadAngle = 0.5236;

  /// An arrow head's length in line widths, or the shaft's length when that
  /// is shorter. Go's `photomarkuputil` uses the same number.
  static const arrowHeadScale = 4.0;

  /// The colors the editor offers.
  static const palette = [
    Color(0xFFE53935),
    Color(0xFFFFB300),
    Color(0xFF43A047),
    Color(0xFF1E88E5),
    Color(0xFF8E24AA),
    Color(0xFF000000),
    Color(0xFFFFFFFF),
  ];

  /// What drew the mark.
  final PhotoMarkupTool tool;

  /// The path a pen or a highlighter followed, or the two points of an
  /// arrow (tail, then tip), a rectangle or an ellipse (opposite corners),
  /// in fractions of the photo.
  final List<Offset> points;

  /// The mark's color. Its alpha is ignored: a highlighter's opacity is
  /// [highlighterOpacity], and every other mark is opaque.
  final Color color;

  /// The line's width as a fraction of the photo's long side.
  final double width;

  /// How hard a stylus pressed at each point, from 0 to 1, one per point of
  /// [points]:
  /// the line there is that fraction of [width]. Null, as for a mouse or a
  /// finger, draws every point at [width].
  final List<double>? pressures;

  /// The mark as `POST /photos/edit/markup` takes it.
  Map<String, Object?> toJson() => {
    'tool': tool.name,
    'points': [
      for (final p in points) {'x': p.dx, 'y': p.dy},
    ],
    'color': {
      'r': (color.r * 255).round(),
      'g': (color.g * 255).round(),
      'b': (color.b * 255).round(),
    },
    'width': width,
    'pressures': ?pressures,
  };

  /// The mark from its JSON, as `GET /photos/edit/markup` answers the marks
  /// kept on a photo (#4644): the inverse of [toJson]. Throws a
  /// [FormatException] for a tool it does not know or a mark it cannot read.
  factory PhotoMarkupMark.fromJson(Map<String, dynamic> json) {
    final name = json['tool'];
    final tool = PhotoMarkupTool.values
        .where((t) => t.draws && t.name == name)
        .firstOrNull;
    final points = json['points'];
    final color = json['color'];
    final width = json['width'];
    final pressures = json['pressures'];
    if (tool == null ||
        points is! List ||
        color is! Map ||
        width is! num ||
        points.any((p) => p is! Map || p['x'] is! num || p['y'] is! num) ||
        pressures != null &&
            (!tool.traces ||
                pressures is! List ||
                pressures.length != points.length ||
                pressures.any((p) => p is! num))) {
      throw FormatException('Not a markup mark: $json');
    }
    int channel(String c) => (color[c] as num? ?? 0).toInt().clamp(0, 255);
    return PhotoMarkupMark(
      tool: tool,
      points: [
        for (final p in points.cast<Map<dynamic, dynamic>>())
          Offset((p['x'] as num).toDouble(), (p['y'] as num).toDouble()),
      ],
      color: Color.fromARGB(255, channel('r'), channel('g'), channel('b')),
      width: width.toDouble(),
      pressures: pressures == null
          ? null
          : [for (final p in pressures as List) (p as num).toDouble()],
    );
  }

  /// The lines the mark is drawn as, in a [size] photo's pixels: the path
  /// itself, then an arrow's two head lines. A rectangle and an ellipse are
  /// one closed path each.
  List<List<Offset>> strokes(Size size) {
    Offset px(Offset p) => Offset(p.dx * size.width, p.dy * size.height);
    final pts = [for (final p in points) px(p)];
    switch (tool) {
      case PhotoMarkupTool.rectangle:
        final a = pts[0], b = pts[1];
        return [
          [a, Offset(b.dx, a.dy), b, Offset(a.dx, b.dy), a],
        ];
      case PhotoMarkupTool.ellipse:
        final rect = Rect.fromPoints(pts[0], pts[1]);
        const n = 96;
        return [
          [
            for (var i = 0; i <= n; i++)
              rect.center +
                  Offset(
                    rect.width / 2 * math.cos(2 * math.pi * i / n),
                    rect.height / 2 * math.sin(2 * math.pi * i / n),
                  ),
          ],
        ];
      case PhotoMarkupTool.arrow:
        final tail = pts[0], tip = pts[1];
        final back = tail - tip;
        final length = back.distance;
        if (length == 0) return [pts];
        final head = math.min(
          arrowHeadScale * width * math.max(size.width, size.height),
          length,
        );
        final u = back / length * head;
        final s = math.sin(arrowHeadAngle), c = math.cos(arrowHeadAngle);
        return [
          [tail, tip],
          [tip, tip + Offset(u.dx * c - u.dy * s, u.dx * s + u.dy * c)],
          [tip, tip + Offset(u.dx * c + u.dy * s, -u.dx * s + u.dy * c)],
        ];
      case PhotoMarkupTool.pen:
      case PhotoMarkupTool.highlighter:
      case PhotoMarkupTool.signature:
      case PhotoMarkupTool.eraser:
        return [pts];
    }
  }

  /// Whether the mark's line passes within [reach] pixels, plus half its
  /// width, of [point], all in a [size] photo's pixels: what the eraser
  /// removes.
  bool touches(Offset point, Size size, {double reach = 0}) {
    final r = width * math.max(size.width, size.height) / 2 + reach;
    for (final line in strokes(size)) {
      if (line.length == 1 && (line.first - point).distance <= r) return true;
      for (var i = 0; i + 1 < line.length; i++) {
        if (_segmentDistance(point, line[i], line[i + 1]) <= r) return true;
      }
    }
    return false;
  }

  static double _segmentDistance(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    final ap = p - a;
    final t = ((ap.dx * ab.dx + ap.dy * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoMarkupMark &&
      other.tool == tool &&
      other.color == color &&
      other.width == width &&
      listEquals(other.points, points) &&
      listEquals(other.pressures, pressures);

  @override
  int get hashCode => Object.hash(
    tool,
    color,
    width,
    Object.hashAll(points),
    pressures == null ? null : Object.hashAll(pressures!),
  );
}

// cspell:ignore photomarkuputil

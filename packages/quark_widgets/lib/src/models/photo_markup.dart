import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'photo_markup_text_coverage.dart';

/// What a drag on the markup editor's photo does (#4196): draw a mark of one
/// kind, place or move a text box (#4641), place the saved signature
/// (#4642), or erase the marks it touches.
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

  /// A text box: a tap places one or opens one to change, a drag moves one.
  text('Text'),

  /// Places the saved `PhotoMarkupSignature`: a tap puts it there, a drag
  /// sizes it. It adds pen marks rather than a mark of its own.
  signature('Signature'),

  /// Removes each whole mark the drag or tap touches. It draws nothing.
  eraser('Eraser');

  const PhotoMarkupTool(this.label);

  /// The tool's name in the editor.
  final String label;

  /// Whether the tool draws a mark of its own kind, in the width the editor
  /// picks, or for [text] the size, which every tool but [signature] and
  /// [eraser] does.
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
/// point (#4643), or a text box's [text] and [size] (#4641).
///
/// Its JSON is the mark `POST /photos/edit/markup` takes, which the Quark
/// renders at full size with the same geometry [PhotoMarkupPainter] draws:
/// round caps and joins, an arrow's head [arrowHeadAngle] off the shaft and
/// [arrowHeadScale] widths long, and a highlighter at [highlighterOpacity].
///
/// Text is set in [fontFamily], the same TTF the Quark draws with, one line
/// per newline with no wrapping: line i's baseline sits [textBaseline] +
/// i × [textLineHeight] ems below the box's top, with no kerning.
@immutable
class PhotoMarkupMark {
  /// Creates a mark.
  const PhotoMarkupMark({
    required this.tool,
    required this.points,
    required this.color,
    this.width = defaultWidth,
    this.pressures,
    this.text = '',
    this.size = defaultTextSize,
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
  /// `MarkupHighlighterOpacity` in `internal/photos` is the same.
  static const highlighterOpacity = 0.4;

  /// The angle, in radians, between an arrow's shaft and each line of its
  /// head (30°). Go's `internal/photos` uses the same number.
  static const arrowHeadAngle = 0.5236;

  /// An arrow head's length in line widths, or the shaft's length when that
  /// is shorter. Go's `internal/photos` uses the same number.
  static const arrowHeadScale = 4.0;

  /// The smallest text the editor offers: its em as a fraction of the
  /// photo's long side.
  static const minTextSize = 0.01;

  /// The largest text the editor offers, as a fraction of the photo's long
  /// side.
  static const maxTextSize = 0.15;

  /// The text size a new editor starts with.
  static const defaultTextSize = 0.04;

  /// How many characters one text box holds, newlines included, as the
  /// Quark accepts.
  static const maxTextRunes = 500;

  /// How many lines one text box holds, as the Quark accepts.
  static const maxTextLines = 20;

  /// How many characters all of one edit's text boxes hold together, as the
  /// Quark accepts.
  static const maxTextRunesPerEdit = 2000;

  /// How far apart a text box's lines are, in ems. Go's
  /// `MarkupTextLineHeight` is the same.
  static const textLineHeight = 1.2;

  /// How far below a text box's top its first baseline sits, in ems. Go's
  /// `MarkupTextBaseline` is the same.
  static const textBaseline = 0.95;

  /// The font text is set in: Go Regular, bundled by this package, the TTF
  /// the Quark draws the save with.
  static const fontFamily = 'GoRegular';

  /// The package [fontFamily] is bundled in.
  static const fontPackage = 'quark_widgets';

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

  /// The line's width as a fraction of the photo's long side. Text has no
  /// line, and ignores it.
  final double width;

  /// How hard a stylus pressed at each point, from 0 to 1, one per point of
  /// [points]:
  /// the line there is that fraction of [width]. Null, as for a mouse or a
  /// finger, draws every point at [width].
  final List<double>? pressures;

  /// What a text box says, one line per newline. Empty for every other
  /// mark.
  final String text;

  /// A text box's font size, its em, as a fraction of the photo's long side.
  /// Every other mark ignores it.
  final double size;

  /// Whether the mark is a text box, whose one point is its top-left.
  bool get isText => tool == PhotoMarkupTool.text;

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
    if (isText) ...{'text': text, 'size': size} else 'width': width,
    'pressures': ?pressures,
  };

  /// The mark from its JSON, as `GET /photos/edit/markup` answers the marks
  /// kept on a photo (#4644): the inverse of [toJson]. Throws a
  /// [FormatException] for a tool it does not know or a mark it cannot read.
  /// A text mark (#4641) carries `text` and `size` and no `width`.
  factory PhotoMarkupMark.fromJson(Map<String, dynamic> json) {
    final name = json['tool'];
    final tool = PhotoMarkupTool.values
        .where((t) => t.draws && t.name == name)
        .firstOrNull;
    final points = json['points'];
    final color = json['color'];
    final pressures = json['pressures'];
    final isText = tool == PhotoMarkupTool.text;
    final width = json['width'] ?? (isText ? defaultWidth : null);
    final text = json['text'];
    final size = json['size'];
    if (tool == null ||
        points is! List ||
        color is! Map ||
        width is! num ||
        (isText && (text is! String || size is! num)) ||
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
      text: isText ? text as String : '',
      size: isText ? (size as num).toDouble() : defaultTextSize,
    );
  }

  /// The mark with [points] or [text] changed.
  PhotoMarkupMark copyWith({List<Offset>? points, String? text}) =>
      PhotoMarkupMark(
        tool: tool,
        points: points ?? this.points,
        color: color,
        width: width,
        pressures: pressures,
        text: text ?? this.text,
        size: size,
      );

  /// Whether [rune] can be in a text box: a newline, or a character
  /// [fontFamily] draws, which is what the Quark accepts.
  static bool canDraw(int rune) {
    if (rune == 0x0A) return true;
    var lo = 0, hi = photoMarkupTextCoverage.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      final (first, last) = photoMarkupTextCoverage[mid];
      if (rune < first) {
        hi = mid - 1;
      } else if (rune > last) {
        lo = mid + 1;
      } else {
        return true;
      }
    }
    return false;
  }

  /// [text] as a text box can hold it: a carriage return or a tab made a
  /// newline or a space, every character [canDraw] refuses dropped, and cut
  /// at [maxTextLines] lines and [maxTextRunes] characters.
  static String cleanText(String text) {
    final kept = StringBuffer();
    var runes = 0, lines = 1;
    for (final r
        in text
            .replaceAll('\r\n', '\n')
            .replaceAll('\r', '\n')
            .replaceAll('\t', ' ')
            .runes) {
      if (!canDraw(r)) continue;
      if (r == 0x0A && ++lines > maxTextLines) break;
      if (++runes > maxTextRunes) break;
      kept.writeCharCode(r);
    }
    return kept.toString();
  }

  /// Whether [text] says something: a text box of only spaces and newlines
  /// is no mark.
  static bool saysSomething(String text) => text.trim().isNotEmpty;

  /// Lays out a text box's [text] at [em] pixels to the em, as
  /// [PhotoMarkupPainter] draws it. The caller disposes of it.
  TextPainter layOutText(double em) => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: fontFamily,
        package: fontPackage,
        fontSize: em,
        color: color.withValues(alpha: 1),
        // The Quark advances each glyph by the font's advance alone.
        fontFeatures: const [
          FontFeature.disable('kern'),
          FontFeature.disable('liga'),
        ],
      ),
    ),
    strutStyle: StrutStyle(
      fontFamily: fontFamily,
      package: fontPackage,
      fontSize: em,
      height: textLineHeight,
      forceStrutHeight: true,
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  /// A text box's box, in a [size] photo's pixels: from its point, as wide
  /// as its longest line and [textLineHeight] ems tall a line. Empty for
  /// every other mark.
  Rect textRect(Size size) {
    if (!isText) return Rect.zero;
    final em = this.size * math.max(size.width, size.height);
    final painter = layOutText(em);
    final width = painter.width;
    painter.dispose();
    final lines = '\n'.allMatches(text).length + 1;
    final p = points.first;
    return Rect.fromLTWH(
      p.dx * size.width,
      p.dy * size.height,
      width,
      lines * textLineHeight * em,
    );
  }

  /// The lines the mark is drawn as, in a [size] photo's pixels: the path
  /// itself, then an arrow's two head lines. A rectangle and an ellipse are
  /// one closed path each, and text has none.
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
      case PhotoMarkupTool.text:
        return const [];
      case PhotoMarkupTool.pen:
      case PhotoMarkupTool.highlighter:
      case PhotoMarkupTool.signature:
      case PhotoMarkupTool.eraser:
        return [pts];
    }
  }

  /// Whether the mark's line passes within [reach] pixels, plus half its
  /// width, of [point], or a text box's box does, all in a [size] photo's
  /// pixels: what the eraser removes.
  bool touches(Offset point, Size size, {double reach = 0}) {
    if (isText) return textRect(size).inflate(reach).contains(point);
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
      other.text == text &&
      other.size == size &&
      listEquals(other.points, points) &&
      listEquals(other.pressures, pressures);

  @override
  int get hashCode => Object.hash(
    tool,
    color,
    width,
    text,
    size,
    Object.hashAll(points),
    pressures == null ? null : Object.hashAll(pressures!),
  );
}

// cspell:ignore liga

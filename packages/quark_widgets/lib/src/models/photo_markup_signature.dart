import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'photo_markup.dart';

/// A person's saved signature for the markup editor (#4642): pen strokes in
/// a box, drawn once on a `PhotoSignaturePad` and placed on any photo after
/// that with [PhotoMarkupTool.signature].
///
/// Each stroke's points are fractions of the box, (0, 0) its top-left and
/// (1, 1) its bottom-right. [aspect] is the box's width over its height, so a
/// placed signature keeps its shape, and [width] is the line's width as a
/// fraction of the box's long side, so it grows with the box.
///
/// Placing it is [place]: each stroke becomes an ordinary
/// [PhotoMarkupTool.pen] mark, so `POST /photos/edit/markup` renders it like
/// any other. Its JSON is what `GET` and `PUT /photos/markup/signature` carry.
@immutable
class PhotoMarkupSignature {
  /// Creates a signature.
  const PhotoMarkupSignature({
    required this.strokes,
    this.aspect = padAspect,
    this.width = defaultWidth,
  });

  /// Makes a signature of [strokes], thinned to what the Quark keeps: at most
  /// [maxStrokes] strokes, [maxStrokePoints] points in each, and [maxPoints]
  /// over them all.
  factory PhotoMarkupSignature.fromStrokes(
    List<List<Offset>> strokes, {
    double aspect = padAspect,
    double width = defaultWidth,
  }) {
    final kept = [
      for (final s in strokes.take(maxStrokes))
        if (s.isNotEmpty) _thin(s, maxStrokePoints),
    ];
    final total = kept.fold<int>(0, (n, s) => n + s.length);
    final share = (maxPoints / math.max(kept.length, 1)).floor();
    return PhotoMarkupSignature(
      strokes: total <= maxPoints
          ? kept
          : [for (final s in kept) _thin(s, share)],
      aspect: aspect,
      width: width,
    );
  }

  /// Reads the signature `GET /photos/markup/signature` returns.
  factory PhotoMarkupSignature.fromJson(Map<String, dynamic> json) =>
      PhotoMarkupSignature(
        aspect: (json['aspect'] as num?)?.toDouble() ?? padAspect,
        width: (json['width'] as num?)?.toDouble() ?? defaultWidth,
        strokes: [
          for (final stroke in (json['strokes'] as List? ?? const []))
            [
              for (final p
                  in ((stroke as Map<String, dynamic>)['points'] as List? ??
                      const []))
                Offset(
                  ((p as Map<String, dynamic>)['x'] as num).toDouble(),
                  (p['y'] as num).toDouble(),
                ),
            ],
        ],
      );

  /// The pad's box, width over height.
  static const padAspect = 3.0;

  /// The line's width on the pad, as a fraction of the box's long side.
  static const defaultWidth = 0.02;

  /// How wide a signature placed with a tap is, as a fraction of the photo's
  /// width.
  static const tapWidth = 0.35;

  /// How many strokes the Quark keeps.
  static const maxStrokes = 32;

  /// How many points the Quark keeps over every stroke.
  static const maxPoints = 4096;

  /// How many points one stroke keeps.
  static const maxStrokePoints = 512;

  /// The lines, each the path the pen followed, in fractions of the box.
  final List<List<Offset>> strokes;

  /// The box's width over its height.
  final double aspect;

  /// The line's width as a fraction of the box's long side.
  final double width;

  /// The signature as `PUT /photos/markup/signature` takes it.
  Map<String, Object?> toJson() => {
    'aspect': aspect,
    'width': width,
    'strokes': [
      for (final s in strokes)
        {
          'points': [
            for (final p in s) {'x': p.dx, 'y': p.dy},
          ],
        },
    ],
  };

  /// The box, in fractions of a [photo]-sized photo, that a signature
  /// [widthFraction] of the photo's width takes when centered on [center],
  /// moved and shrunk to stay on the photo.
  Rect boxAt(Offset center, Size photo, {double widthFraction = tapWidth}) {
    final w = widthFraction * photo.width;
    return _fit(
      Rect.fromCenter(
        center: Offset(center.dx * photo.width, center.dy * photo.height),
        width: w,
        height: w / aspect,
      ),
      photo,
    );
  }

  /// The box, in fractions of a [photo]-sized photo, a drag from [from] to
  /// [to] spans: it starts at [from] and reaches toward [to] as far as the
  /// drag's longer reach allows at the signature's shape, moved and shrunk
  /// to stay on the photo. [from] and [to] are fractions of the photo.
  Rect boxSpanning(Offset from, Offset to, Size photo) {
    final a = Offset(from.dx * photo.width, from.dy * photo.height);
    final d = Offset(to.dx * photo.width, to.dy * photo.height) - a;
    final w = math.max(d.dx.abs(), d.dy.abs() * aspect);
    final h = w / aspect;
    return _fit(
      Rect.fromLTWH(
        d.dx < 0 ? a.dx - w : a.dx,
        d.dy < 0 ? a.dy - h : a.dy,
        w,
        h,
      ),
      photo,
    );
  }

  /// The pen marks, in [color], that draw the signature in [box], a
  /// rectangle in fractions of a [photo]-sized photo.
  List<PhotoMarkupMark> place(Rect box, Size photo, Color color) {
    final long = math.max(box.width * photo.width, box.height * photo.height);
    final markWidth = (width * long / math.max(photo.width, photo.height))
        .clamp(minPlacedWidth, maxPlacedWidth);
    return [
      for (final s in strokes)
        PhotoMarkupMark(
          tool: PhotoMarkupTool.pen,
          points: [
            for (final p in s)
              Offset(
                (box.left + p.dx * box.width).clamp(0.0, 1.0),
                (box.top + p.dy * box.height).clamp(0.0, 1.0),
              ),
          ],
          color: color,
          width: markWidth,
        ),
    ];
  }

  /// The thinnest line a placed signature draws, as a fraction of the
  /// photo's long side.
  static const minPlacedWidth = 0.001;

  /// The widest line a placed signature draws, the widest the Quark takes.
  static const maxPlacedWidth = 0.1;

  /// [box], in pixels of a [photo]-sized photo, shrunk to fit on it and
  /// moved onto it, as fractions of the photo.
  static Rect _fit(Rect box, Size photo) {
    final scale = math.min(
      1.0,
      math.min(photo.width / box.width, photo.height / box.height),
    );
    final w = box.width * scale, h = box.height * scale;
    final left = (box.center.dx - w / 2).clamp(0.0, photo.width - w);
    final top = (box.center.dy - h / 2).clamp(0.0, photo.height - h);
    return Rect.fromLTWH(
      left / photo.width,
      top / photo.height,
      w / photo.width,
      h / photo.height,
    );
  }

  /// Every n-th point of [line], so it keeps at most [max], and always its
  /// last.
  static List<Offset> _thin(List<Offset> line, int max) {
    if (line.length <= max) return line;
    final step = (line.length / (max - 1)).ceil();
    return [for (var i = 0; i < line.length - 1; i += step) line[i], line.last];
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoMarkupSignature &&
      other.aspect == aspect &&
      other.width == width &&
      other.strokes.length == strokes.length &&
      Iterable.generate(
        strokes.length,
      ).every((i) => listEquals(other.strokes[i], strokes[i]));

  @override
  int get hashCode => Object.hash(
    aspect,
    width,
    Object.hashAll([for (final s in strokes) Object.hashAll(s)]),
  );
}

// cspell:ignore gcode toolpath
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'quark_gcode_toolpath.dart';

/// The caps a `QuarkGcodeParser` holds a file to.
class QuarkGcodeLimits {
  /// Creates limits; the defaults suit a phone.
  const QuarkGcodeLimits({
    this.maxSegments = 2000000,
    this.maxLineBytes = 1024,
    this.arcSegmentLength = 1,
  });

  /// The most moves kept, extrusions and travels together. Each costs 16
  /// bytes, so the default holds a toolpath in about 32 MB however large
  /// the file. A file with more stops being read there and its toolpath is
  /// marked truncated.
  final int maxSegments;

  /// The most of a line kept while it waits for the next chunk. The rest of a
  /// longer line, never a real command, is skipped, so a file with no line
  /// breaks costs no more than this.
  final int maxLineBytes;

  /// The longest straight piece an arc (`G2`, `G3`) is drawn with, in
  /// millimeters. An arc never takes fewer than one piece per ten degrees of
  /// its sweep, nor more than 128.
  final double arcSegmentLength;
}

/// Reads G-code a chunk at a time into a toolpath grouped by layer (#3229),
/// so a 200 MB print file costs its moves, never its text.
///
/// Feed it with [add] in whatever pieces the bytes arrive in, split
/// anywhere, and call [finish] for the toolpath. Stop feeding once [isFull]:
/// the segment cap is reached and the rest of the file would be dropped
/// anyway.
///
/// It reads the commands a slicer writes for a 3D printer:
/// - `G0`, `G1`: straight moves. A move whose `E` grows lays down material;
///   any other move that changes X or Y is a travel.
/// - `G2`, `G3`: clockwise and counterclockwise arcs, by center offset
///   (`I`, `J`) or radius (`R`), drawn as straight pieces.
/// - `G90`, `G91`: absolute and relative coordinates, `E` included;
///   `M82`, `M83` the same for `E` alone.
/// - `G92`: sets the current position, usually `G92 E0`.
/// - `G20`, `G21`: inches and millimeters.
///
/// Comments (`;` and parentheses), line numbers (`N`) and checksums (`*`)
/// are skipped, and so is every other command.
///
/// A layer begins at the first extrusion at a new height, so a Z hop
/// between islands does not split one. Travels made since the last
/// extrusion belong to the layer the next extrusion lands in.
class QuarkGcodeParser {
  /// Creates a parser held to [limits].
  QuarkGcodeParser({this.limits = const QuarkGcodeLimits()})
    : _line = Uint8List(limits.maxLineBytes);

  /// The caps the file is held to.
  final QuarkGcodeLimits limits;

  /// How far apart two heights are before they are different layers, in
  /// millimeters.
  static const double layerTolerance = 1e-3;

  final Uint8List _line;
  int _lineLength = 0;
  bool _lineOverflow = false;

  double _x = 0, _y = 0, _z = 0, _e = 0;
  bool _absolute = true;
  bool _absoluteE = true;
  double _scale = 1;

  final _FloatBuffer _extrusions = _FloatBuffer();
  final _FloatBuffer _travels = _FloatBuffer();
  final List<({double z, int extrusionStart, int travelStart})> _layers = [];

  /// Where in [_travels] the travels since the last extrusion begin.
  int _pendingTravels = 0;
  bool _full = false;

  double _minX = double.infinity, _minY = double.infinity;
  double _maxX = double.negativeInfinity, _maxY = double.negativeInfinity;
  double _travelMinX = double.infinity, _travelMinY = double.infinity;
  double _travelMaxX = double.negativeInfinity;
  double _travelMaxY = double.negativeInfinity;

  /// Whether the segment cap is reached, after which nothing more is kept.
  bool get isFull => _full;

  /// How many moves are kept so far.
  int get segmentCount => (_extrusions.length + _travels.length) ~/ 4;

  /// Reads the complete lines in [bytes], keeping a line cut off at the end
  /// for the next call.
  void add(List<int> bytes) {
    var start = 0;
    for (var i = 0; i < bytes.length; i++) {
      final byte = bytes[i];
      if (byte != _newline && byte != _carriageReturn) continue;
      if (_lineLength == 0 && !_lineOverflow) {
        _parseLine(bytes, start, i);
      } else {
        _append(bytes, start, i);
        _parseLine(_line, 0, _lineLength);
        _lineLength = 0;
        _lineOverflow = false;
      }
      start = i + 1;
    }
    _append(bytes, start, bytes.length);
  }

  /// Reads the last line, if the file did not end with a line break, and
  /// gives back the toolpath. [truncated] marks it as cut short by the
  /// caller, which stopped reading before the end of the file.
  QuarkGcodeToolpath finish({bool truncated = false}) {
    if (_lineLength > 0) _parseLine(_line, 0, _lineLength);
    _lineLength = 0;
    _lineOverflow = false;
    final extrusions = _extrusions.view;
    final travels = _travels.view;
    final layers = <QuarkGcodeLayer>[];
    for (var i = 0; i < _layers.length; i++) {
      final layer = _layers[i];
      final last = i == _layers.length - 1;
      final next = last ? null : _layers[i + 1];
      layers.add(
        QuarkGcodeLayer(
          z: layer.z,
          extrusions: Float32List.sublistView(
            extrusions,
            layer.extrusionStart,
            next?.extrusionStart ?? extrusions.length,
          ),
          travels: Float32List.sublistView(
            travels,
            layer.travelStart,
            next?.travelStart ?? travels.length,
          ),
        ),
      );
    }
    final bounds = _minX.isFinite
        ? Rect.fromLTRB(_minX, _minY, _maxX, _maxY)
        : _travelMinX.isFinite
        ? Rect.fromLTRB(_travelMinX, _travelMinY, _travelMaxX, _travelMaxY)
        : Rect.zero;
    return QuarkGcodeToolpath(
      layers: layers,
      bounds: bounds,
      isTruncated: truncated || _full,
    );
  }

  /// Carries `bytes[start, end)` over into the partial line, up to the cap.
  void _append(List<int> bytes, int start, int end) {
    final room = _line.length - _lineLength;
    final count = end - start;
    if (count > room) _lineOverflow = true;
    final take = math.min(count, room);
    if (take <= 0) return;
    _line.setRange(_lineLength, _lineLength + take, bytes, start);
    _lineLength += take;
  }

  // The words of the line being read; NaN when the line lacks one.
  double _wordX = double.nan, _wordY = double.nan, _wordZ = double.nan;
  double _wordE = double.nan, _wordI = double.nan, _wordJ = double.nan;
  double _wordR = double.nan;

  void _parseLine(List<int> bytes, int start, int end) {
    if (_full) return;
    var command = -1;
    var isG = false;
    _wordX = _wordY = _wordZ = _wordE = _wordI = _wordJ = _wordR = double.nan;
    var i = start;
    while (i < end) {
      final byte = bytes[i];
      if (byte == _semicolon || byte == _asterisk) break;
      if (byte == _openParen) {
        while (i < end && bytes[i] != _closeParen) {
          i++;
        }
        i++;
        continue;
      }
      final letter = byte & ~0x20; // upper case
      if (letter < _upperA || letter > _upperZ) {
        i++;
        continue;
      }
      // Read the number after the letter by hand: no string per word.
      i++;
      while (i < end && bytes[i] == _space) {
        i++;
      }
      var negative = false;
      if (i < end && (bytes[i] == _minus || bytes[i] == _plus)) {
        negative = bytes[i] == _minus;
        i++;
      }
      var value = 0.0;
      var digits = 0;
      while (i < end && bytes[i] >= _zero && bytes[i] <= _nine) {
        value = value * 10 + (bytes[i] - _zero);
        digits++;
        i++;
      }
      if (i < end && bytes[i] == _dot) {
        i++;
        var place = 0.1;
        while (i < end && bytes[i] >= _zero && bytes[i] <= _nine) {
          value += (bytes[i] - _zero) * place;
          place /= 10;
          digits++;
          i++;
        }
      }
      if (digits == 0) continue;
      if (negative) value = -value;
      switch (letter) {
        case _upperG || _upperM when command == -1:
          // `G1.1` and the like are not moves; only whole codes count.
          if (value == value.truncateToDouble()) {
            command = value.toInt();
            isG = letter == _upperG;
          } else {
            return;
          }
        case _upperX:
          _wordX = value;
        case _upperY:
          _wordY = value;
        case _upperZ:
          _wordZ = value;
        case _upperE:
          _wordE = value;
        case _upperI:
          _wordI = value;
        case _upperJ:
          _wordJ = value;
        case _upperR:
          _wordR = value;
      }
    }
    if (command == -1) return;
    if (!isG) {
      if (command == 82) _absoluteE = true;
      if (command == 83) _absoluteE = false;
      return;
    }
    switch (command) {
      case 0 || 1:
        _move(arc: 0);
      case 2:
        _move(arc: -1);
      case 3:
        _move(arc: 1);
      case 20:
        _scale = 25.4;
      case 21:
        _scale = 1;
      case 90:
        _absolute = _absoluteE = true;
      case 91:
        _absolute = _absoluteE = false;
      case 92:
        if (!_wordX.isNaN) _x = _wordX * _scale;
        if (!_wordY.isNaN) _y = _wordY * _scale;
        if (!_wordZ.isNaN) _z = _wordZ * _scale;
        if (!_wordE.isNaN) _e = _wordE * _scale;
        // `G92` alone zeroes every axis.
        if (_wordX.isNaN && _wordY.isNaN && _wordZ.isNaN && _wordE.isNaN) {
          _x = _y = _z = _e = 0;
        }
    }
  }

  double _target(double word, double current) => word.isNaN
      ? current
      : _absolute
      ? word * _scale
      : current + word * _scale;

  /// A move to the line's words: straight when [arc] is 0, clockwise when
  /// it is -1 and counterclockwise when it is 1.
  void _move({required int arc}) {
    final x = _target(_wordX, _x), y = _target(_wordY, _y);
    final z = _target(_wordZ, _z);
    var extruding = false;
    if (!_wordE.isNaN) {
      final e = _wordE * _scale;
      extruding = _absoluteE ? e > _e : e > 0;
      _e = _absoluteE ? e : _e + e;
    }
    final x0 = _x, y0 = _y;
    _x = x;
    _y = y;
    _z = z;
    if (arc == 0) {
      if (x != x0 || y != y0) _segment(x0, y0, x, y, extruding);
      return;
    }
    _arc(x0, y0, x, y, clockwise: arc < 0, extruding: extruding);
  }

  void _arc(
    double x0,
    double y0,
    double x1,
    double y1, {
    required bool clockwise,
    required bool extruding,
  }) {
    double cx, cy;
    if (!_wordI.isNaN || !_wordJ.isNaN) {
      // I and J are offsets from the start, whatever G90 or G91 says.
      cx = x0 + (_wordI.isNaN ? 0 : _wordI * _scale);
      cy = y0 + (_wordJ.isNaN ? 0 : _wordJ * _scale);
    } else if (!_wordR.isNaN) {
      // The center sits on the chord's perpendicular bisector; a negative R
      // takes the longer way round.
      final r = _wordR * _scale;
      final dx = x1 - x0, dy = y1 - y0;
      final chord = math.sqrt(dx * dx + dy * dy);
      if (chord == 0 || chord > 2 * r.abs() + 1e-6) {
        _segment(x0, y0, x1, y1, extruding);
        return;
      }
      final h = math.sqrt(math.max(0, r * r - chord * chord / 4));
      // Right of the chord, walking from start to end, for a short
      // clockwise arc; left for a short counterclockwise one.
      final side = (clockwise ? -1 : 1) * (r < 0 ? -1 : 1);
      cx = (x0 + x1) / 2 - side * h * dy / chord;
      cy = (y0 + y1) / 2 + side * h * dx / chord;
    } else {
      if (x0 != x1 || y0 != y1) _segment(x0, y0, x1, y1, extruding);
      return;
    }
    final radius = math.sqrt((x0 - cx) * (x0 - cx) + (y0 - cy) * (y0 - cy));
    final start = math.atan2(y0 - cy, x0 - cx);
    var sweep = math.atan2(y1 - cy, x1 - cx) - start;
    if (clockwise) {
      if (sweep >= -1e-9) sweep -= 2 * math.pi;
    } else {
      if (sweep <= 1e-9) sweep += 2 * math.pi;
    }
    final pieces = math
        .max(
          (sweep.abs() / (math.pi / 18)).ceil(),
          (sweep.abs() * radius / limits.arcSegmentLength).ceil(),
        )
        .clamp(1, 128);
    var px = x0, py = y0;
    for (var k = 1; k <= pieces; k++) {
      final angle = start + sweep * k / pieces;
      final nx = k == pieces ? x1 : cx + radius * math.cos(angle);
      final ny = k == pieces ? y1 : cy + radius * math.sin(angle);
      _segment(px, py, nx, ny, extruding);
      px = nx;
      py = ny;
    }
  }

  void _segment(double x0, double y0, double x1, double y1, bool extruding) {
    if (_full) return;
    if (segmentCount >= limits.maxSegments) {
      _full = true;
      return;
    }
    if (!extruding) {
      _travels.add4(x0, y0, x1, y1);
      _travelMinX = math.min(_travelMinX, math.min(x0, x1));
      _travelMinY = math.min(_travelMinY, math.min(y0, y1));
      _travelMaxX = math.max(_travelMaxX, math.max(x0, x1));
      _travelMaxY = math.max(_travelMaxY, math.max(y0, y1));
      return;
    }
    if (_layers.isEmpty || (_z - _layers.last.z).abs() > layerTolerance) {
      _layers.add((
        z: _z,
        extrusionStart: _extrusions.length,
        // The first layer also takes the travels before it.
        travelStart: _layers.isEmpty ? 0 : _pendingTravels,
      ));
    }
    _extrusions.add4(x0, y0, x1, y1);
    _pendingTravels = _travels.length;
    _minX = math.min(_minX, math.min(x0, x1));
    _minY = math.min(_minY, math.min(y0, y1));
    _maxX = math.max(_maxX, math.max(x0, x1));
    _maxY = math.max(_maxY, math.max(y0, y1));
  }

  static const int _newline = 0x0A, _carriageReturn = 0x0D, _space = 0x20;
  static const int _semicolon = 0x3B, _asterisk = 0x2A;
  static const int _openParen = 0x28, _closeParen = 0x29;
  static const int _minus = 0x2D, _plus = 0x2B, _dot = 0x2E;
  static const int _zero = 0x30, _nine = 0x39;
  static const int _upperA = 0x41, _upperZ = 0x5A;
  static const int _upperE = 0x45, _upperG = 0x47, _upperI = 0x49;
  static const int _upperJ = 0x4A, _upperM = 0x4D, _upperR = 0x52;
  static const int _upperX = 0x58, _upperY = 0x59;
}

/// Reads a whole G-code file held in [bytes]; a convenience for a file
/// already small enough to hold. A large file goes through
/// [QuarkGcodeParser.add] a chunk at a time instead.
QuarkGcodeToolpath parseQuarkGcode(
  Uint8List bytes, {
  QuarkGcodeLimits limits = const QuarkGcodeLimits(),
}) => (QuarkGcodeParser(limits: limits)..add(bytes)).finish();

/// A growable list of 32-bit floats.
class _FloatBuffer {
  Float32List _data = Float32List(1024);
  int length = 0;

  void add4(double a, double b, double c, double d) {
    if (length + 4 > _data.length) {
      _data = Float32List(_data.length * 2)..setRange(0, length, _data);
    }
    _data[length] = a;
    _data[length + 1] = b;
    _data[length + 2] = c;
    _data[length + 3] = d;
    length += 4;
  }

  /// What has been added, without copying it.
  Float32List get view => Float32List.sublistView(_data, 0, length);
}

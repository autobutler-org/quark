// cspell:ignore Nayuki

import 'dart:convert';

/// The modules of a QR code: a square of [size] by [size], each dark or light.
///
/// [encode] is the Dart port of the photo frame's encoder,
/// `internal/server/frame/assets/qr.js` (#3435), so the app and the frame
/// draw the same code for the same text: byte mode, error correction level M,
/// versions 1 to 10 (up to 213 bytes of UTF-8). It follows ISO/IEC 18004 and
/// the structure of Project Nayuki's reference encoder.
class QrMatrix {
  QrMatrix._(this.size, this._dark);

  /// Modules per side, 21 to 57, without the quiet zone.
  final int size;

  final List<List<bool>> _dark;

  /// Whether the module at column [x], row [y] is dark.
  bool isDark(int x, int y) => _dark[y][x];

  /// The code for [text], or null when it is longer than version 10 holds.
  /// [mask] forces one of the eight masks, for tests; null picks the one the
  /// standard's penalty scores lowest, as a reader prefers.
  static QrMatrix? encode(String text, {int? mask}) {
    final bytes = utf8.encode(text);
    var version = 1;
    while (version <= 10 &&
        4 + (version <= 9 ? 8 : 16) + bytes.length * 8 >
            _dataCodewords(version) * 8) {
      version++;
    }
    if (version > 10) return null;
    return _Builder(version, _codewords(bytes, version)).build(mask);
  }
}

// Level M, by version: error correction codewords per block, and blocks.
const _ecc = [0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26];
const _blocks = [0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5];

final _masks = <bool Function(int x, int y)>[
  (x, y) => (x + y) % 2 == 0,
  (x, y) => y % 2 == 0,
  (x, y) => x % 3 == 0,
  (x, y) => (x + y) % 3 == 0,
  (x, y) => (x ~/ 3 + y ~/ 2) % 2 == 0,
  (x, y) => x * y % 2 + x * y % 3 == 0,
  (x, y) => (x * y % 2 + x * y % 3) % 2 == 0,
  (x, y) => ((x + y) % 2 + x * y % 3) % 2 == 0,
];

bool _bit(int value, int i) => (value >> i) & 1 != 0;

int _rawModules(int version) {
  var n = (16 * version + 128) * version + 64;
  if (version >= 2) {
    final align = version ~/ 7 + 2;
    n -= (25 * align - 10) * align - 55 + (version >= 7 ? 36 : 0);
  }
  return n;
}

int _dataCodewords(int version) =>
    _rawModules(version) ~/ 8 - _ecc[version] * _blocks[version];

/// Multiplies in GF(2^8) with the polynomial 0x11D, for Reed-Solomon.
int _mul(int x, int y) {
  var z = 0;
  for (var i = 7; i >= 0; i--) {
    z = ((z << 1) ^ ((z >> 7) * 0x11d)) ^ (((y >> i) & 1) * x);
  }
  return z & 0xff;
}

List<int> _eccFor(List<int> data, int degree) {
  final divisor = List<int>.generate(degree, (i) => i == degree - 1 ? 1 : 0);
  for (var i = 0, root = 1; i < degree; i++, root = _mul(root, 2)) {
    for (var k = 0; k < degree; k++) {
      divisor[k] =
          _mul(divisor[k], root) ^ (k + 1 < degree ? divisor[k + 1] : 0);
    }
  }
  final remainder = List<int>.filled(degree, 0, growable: true);
  for (final b in data) {
    final factor = b ^ remainder.removeAt(0);
    remainder.add(0);
    for (var n = 0; n < degree; n++) {
      remainder[n] ^= _mul(divisor[n], factor);
    }
  }
  return remainder;
}

/// The data codewords, then each block's error correction, interleaved.
List<int> _codewords(List<int> bytes, int version) {
  final bits = <int>[];
  void put(int value, int length) {
    for (var i = length - 1; i >= 0; i--) {
      bits.add((value >> i) & 1);
    }
  }

  put(4, 4);
  put(bytes.length, version <= 9 ? 8 : 16);
  for (final b in bytes) {
    put(b, 8);
  }
  final count = _dataCodewords(version);
  final terminator = count * 8 - bits.length;
  put(0, terminator < 4 ? terminator : 4);
  put(0, (8 - bits.length % 8) % 8);
  final data = <int>[
    for (var i = 0; i < bits.length; i += 8)
      bits.sublist(i, i + 8).fold(0, (byte, bit) => byte << 1 | bit),
  ];
  for (var pad = 0xec; data.length < count; pad ^= 0xfd) {
    data.add(pad);
  }

  final blockCount = _blocks[version];
  final ecc = _ecc[version];
  final raw = _rawModules(version) ~/ 8;
  final shortBlocks = blockCount - raw % blockCount;
  final shortLength = raw ~/ blockCount;
  final blocks = <List<int>>[];
  for (var b = 0, k = 0; b < blockCount; b++) {
    final block = data.sublist(
      k,
      k + shortLength - ecc + (b < shortBlocks ? 0 : 1),
    );
    k += block.length;
    final correction = _eccFor(block, ecc);
    if (b < shortBlocks) block.add(0);
    blocks.add([...block, ...correction]);
  }
  return [
    for (var n = 0; n < blocks[0].length; n++)
      for (var b = 0; b < blocks.length; b++)
        // A short block's padding byte is not part of the code.
        if (n != shortLength - ecc || b >= shortBlocks) blocks[b][n],
  ];
}

/// Lays the fixed patterns and the codewords out on the grid, then masks it.
class _Builder {
  _Builder(this.version, this.words)
    : size = version * 4 + 17,
      dark = List.generate(version * 4 + 17, (_) {
        return List.filled(version * 4 + 17, false);
      }),
      fixed = List.generate(version * 4 + 17, (_) {
        return List.filled(version * 4 + 17, false);
      });

  final int version;
  final List<int> words;
  final int size;
  final List<List<bool>> dark;
  final List<List<bool>> fixed;

  void _set(int x, int y, bool isDark) {
    dark[y][x] = isDark;
    fixed[y][x] = true;
  }

  void _square(int cx, int cy, int radius, bool Function(int distance) lit) {
    for (var dy = -radius; dy <= radius; dy++) {
      for (var dx = -radius; dx <= radius; dx++) {
        final x = cx + dx;
        final y = cy + dy;
        if (x >= 0 && x < size && y >= 0 && y < size) {
          final distance = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
          _set(x, y, lit(distance));
        }
      }
    }
  }

  void _format(int mask) {
    var rem = mask;
    for (var i = 0; i < 10; i++) {
      rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    }
    final bits = ((mask << 10) | rem) ^ 0x5412;
    for (var i = 0; i < 15; i++) {
      _set(
        8,
        i < 6
            ? i
            : i < 8
            ? i + 1
            : size - 15 + i,
        _bit(bits, i),
      );
      _set(
        i < 8
            ? size - 1 - i
            : i < 9
            ? 7
            : 14 - i,
        8,
        _bit(bits, i),
      );
    }
    _set(8, size - 8, true);
  }

  QrMatrix build(int? forcedMask) {
    for (var i = 0; i < size; i++) {
      _set(6, i, i % 2 == 0);
      _set(i, 6, i % 2 == 0);
    }
    bool finder(int d) => d != 2 && d != 4;
    _square(3, 3, 4, finder);
    _square(size - 4, 3, 4, finder);
    _square(3, size - 4, 4, finder);
    if (version > 1) {
      final count = version ~/ 7 + 2;
      final step = (version * 8 + count * 3 + 5) ~/ (count * 4 - 4) * 2;
      final positions = [6];
      for (var p = size - 7; positions.length < count; p -= step) {
        positions.insert(1, p);
      }
      final last = count - 1;
      for (var a = 0; a <= last; a++) {
        for (var b = 0; b <= last; b++) {
          // No alignment pattern where a finder pattern is.
          if (!(a == 0 && (b == 0 || b == last)) && !(a == last && b == 0)) {
            _square(positions[a], positions[b], 2, (d) => d != 1);
          }
        }
      }
    }
    _format(0);
    if (version >= 7) {
      var rem = version;
      for (var i = 0; i < 12; i++) {
        rem = (rem << 1) ^ ((rem >> 11) * 0x1f25);
      }
      final bits = (version << 12) | rem;
      for (var i = 0; i < 18; i++) {
        _set(size - 11 + i % 3, i ~/ 3, _bit(bits, i));
        _set(i ~/ 3, size - 11 + i % 3, _bit(bits, i));
      }
    }

    // The codewords zigzag up and down two columns at a time from the right,
    // around the fixed patterns.
    var n = 0;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (var vert = 0; vert < size; vert++) {
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          final y = ((right + 1) & 2) == 0 ? size - 1 - vert : vert;
          if (!fixed[y][x]) {
            dark[y][x] =
                n < words.length * 8 && _bit(words[n >> 3], 7 - (n & 7));
            n++;
          }
        }
      }
    }

    var best = forcedMask ?? 0;
    if (forcedMask == null) {
      int? lowest;
      for (var m = 0; m < 8; m++) {
        _applyMask(m);
        final score = _penalty();
        if (lowest == null || score < lowest) {
          lowest = score;
          best = m;
        }
        _applyMask(m);
      }
    }
    _applyMask(best);
    return QrMatrix._(size, dark);
  }

  /// Flips every data module the mask selects and writes its format bits.
  /// Applying a mask twice undoes it, apart from the format bits.
  void _applyMask(int mask) {
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        if (!fixed[y][x] && _masks[mask](x, y)) dark[y][x] = !dark[y][x];
      }
    }
    _format(mask);
  }

  static final _runs = RegExp(r'0{5,}|1{5,}');

  /// The standard's penalty: runs of one color, 2x2 blocks, patterns that look
  /// like a finder, and dark against light. The lowest reads easiest.
  int _penalty() {
    var score = 0;
    var lit = 0;
    void line(bool Function(int i) get) {
      final s = StringBuffer();
      for (var i = 0; i < size; i++) {
        s.write(get(i) ? '1' : '0');
      }
      for (final run in _runs.allMatches(s.toString())) {
        score += run.end - run.start - 2;
      }
      // The padding is light, so a finder-like run always has four modules
      // on each side to look at.
      final padded = '0000${s}0000';
      for (
        var at = padded.indexOf('1011101');
        at >= 0;
        at = padded.indexOf('1011101', at + 1)
      ) {
        if (padded.substring(at - 4, at) == '0000' ||
            padded.substring(at + 7, at + 11) == '0000') {
          score += 40;
        }
      }
    }

    for (var y = 0; y < size; y++) {
      line((x) => dark[y][x]);
      line((x) => dark[x][y]);
      for (var x = 0; x < size; x++) {
        if (dark[y][x]) lit++;
        if (x + 1 < size &&
            y + 1 < size &&
            dark[y][x] == dark[y][x + 1] &&
            dark[y][x] == dark[y + 1][x] &&
            dark[y][x] == dark[y + 1][x + 1]) {
          score += 3;
        }
      }
    }
    final total = size * size;
    return score + (((lit * 20 - total * 10).abs() / total).ceil() - 1) * 10;
  }
}

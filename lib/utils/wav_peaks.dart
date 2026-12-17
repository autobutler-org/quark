import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

/// Measures the waveform of a WAV file as it streams past (#4929): the
/// loudest sample in each of [WavPeaks.count] equal stretches of the
/// recording, from 0 (silence) to 255 (full scale), the shape the Quark keeps
/// as an audio file's `peaks`.
///
/// Only the headers and one partial sample frame are ever held, so a file of
/// any length costs a few kilobytes: the bytes go by once, in the chunks the
/// stream hands over. It reads integer PCM of 8, 16, 24 and 32 bits and IEEE
/// floats of 32 and 64 bits, plain or in a `WAVE_FORMAT_EXTENSIBLE` header,
/// any number of channels. Anything else, a compressed WAV, a file that is
/// not a WAV, or one with no samples, measures to null.
class WavPeaks {
  WavPeaks._();

  /// How many peaks a recording is measured to: enough for the widest
  /// player, and well under the 1024 the Quark takes.
  static const int count = 512;

  /// The most of a header's `fmt ` chunk read; a real one is 16 to 40 bytes.
  static const int _maxFormatBytes = 1024;

  /// Measures the WAV [bytes] carries. [length] is the whole file's size
  /// when known, which stands in for a `data` size a recorder never filled
  /// in. [canceled] is asked between chunks; once it says yes the stream is
  /// let go and nothing is measured.
  static Future<Uint8List?> measure(
    Stream<List<int>> bytes, {
    int? length,
    bool Function()? canceled,
  }) async {
    final reader = _ChunkReader(StreamIterator(bytes));
    try {
      return await _measure(reader, length, canceled ?? () => false);
    } finally {
      await reader.cancel();
    }
  }

  static Future<Uint8List?> _measure(
    _ChunkReader reader,
    int? length,
    bool Function() canceled,
  ) async {
    final riff = await reader.read(12);
    if (riff == null || _tag(riff, 0) != 'RIFF' || _tag(riff, 8) != 'WAVE') {
      return null;
    }
    _Format? format;
    while (true) {
      if (canceled()) return null;
      final header = await reader.read(8);
      if (header == null) return null;
      final id = _tag(header, 0);
      final size = ByteData.sublistView(header).getUint32(4, Endian.little);
      if (id == 'data') {
        final fmt = format;
        if (fmt == null) return null;
        var dataSize = size;
        final remaining = length == null ? null : length - reader.consumed;
        if (remaining != null &&
            (dataSize == 0 || dataSize == 0xFFFFFFFF || dataSize > remaining)) {
          dataSize = remaining;
        }
        return _measureSamples(reader, fmt, dataSize, canceled);
      }
      if (id == 'fmt ') {
        if (size > _maxFormatBytes) return null;
        final body = await reader.read(size + size % 2);
        if (body == null) return null;
        format = _Format.parse(body, size);
        if (format == null) return null;
      } else if (!await reader.skip(size + size % 2)) {
        return null;
      }
    }
  }

  static Future<Uint8List?> _measureSamples(
    _ChunkReader reader,
    _Format format,
    int dataSize,
    bool Function() canceled,
  ) async {
    final frames = dataSize ~/ format.blockAlign;
    if (frames <= 0) return null;
    final buckets = math.min(count, frames);
    final peaks = Float64List(buckets);
    var frame = 0;
    // A sample frame may straddle two chunks: its first part waits here.
    var carry = Uint8List(0);
    await for (final chunk in reader.rest(frames * format.blockAlign)) {
      if (canceled()) return null;
      final block = carry.isEmpty
          ? chunk
          : (BytesBuilder(copy: false)
                  ..add(carry)
                  ..add(chunk))
                .takeBytes();
      final data = ByteData.sublistView(block);
      var offset = 0;
      for (
        ;
        offset + format.blockAlign <= block.length && frame < frames;
        offset += format.blockAlign
      ) {
        var loudest = 0.0;
        for (var channel = 0; channel < format.channels; channel++) {
          final sample = format
              .sample(data, offset + channel * format.bytesPerSample)
              .abs();
          if (sample > loudest) loudest = sample;
        }
        final bucket = frame * buckets ~/ frames;
        if (loudest > peaks[bucket]) peaks[bucket] = loudest;
        frame++;
      }
      carry = Uint8List.fromList(Uint8List.sublistView(block, offset));
    }
    if (frame == 0) return null;
    return Uint8List.fromList([
      for (final peak in peaks) (peak.clamp(0.0, 1.0) * 255).round(),
    ]);
  }

  static String _tag(Uint8List bytes, int at) =>
      String.fromCharCodes(bytes, at, at + 4);
}

/// The sample layout a WAV's `fmt ` chunk names.
class _Format {
  _Format(this.channels, this.blockAlign, this.bytesPerSample, this.isFloat);

  final int channels;
  final int blockAlign;
  final int bytesPerSample;
  final bool isFloat;

  static const _pcm = 1;
  static const _float = 3;
  static const _extensible = 0xFFFE;

  /// The layout [body] describes, or null for one this cannot read.
  static _Format? parse(Uint8List body, int size) {
    if (size < 16) return null;
    final data = ByteData.sublistView(body);
    var tag = data.getUint16(0, Endian.little);
    final channels = data.getUint16(2, Endian.little);
    final blockAlign = data.getUint16(12, Endian.little);
    final bits = data.getUint16(14, Endian.little);
    if (tag == _extensible) {
      // The real format is the first two bytes of the sub-format GUID.
      if (size < 26) return null;
      tag = data.getUint16(24, Endian.little);
    }
    final bytesPerSample = bits ~/ 8;
    final isFloat = tag == _float;
    final readable = isFloat
        ? bits == 32 || bits == 64
        : tag == _pcm && const {8, 16, 24, 32}.contains(bits);
    if (!readable ||
        channels == 0 ||
        bits % 8 != 0 ||
        blockAlign < channels * bytesPerSample) {
      return null;
    }
    return _Format(channels, blockAlign, bytesPerSample, isFloat);
  }

  /// The sample at [at], from -1 to 1.
  double sample(ByteData data, int at) {
    if (isFloat) {
      return bytesPerSample == 4
          ? data.getFloat32(at, Endian.little)
          : data.getFloat64(at, Endian.little);
    }
    switch (bytesPerSample) {
      case 1:
        return (data.getUint8(at) - 128) / 128;
      case 2:
        return data.getInt16(at, Endian.little) / 32768;
      case 3:
        final value =
            data.getUint8(at) |
            data.getUint8(at + 1) << 8 |
            data.getInt8(at + 2) << 16;
        return value / 8388608;
      default:
        return data.getInt32(at, Endian.little) / 2147483648;
    }
  }
}

/// Reads a byte stream a few bytes at a time for headers, then hands the
/// rest over in whole sample frames, holding no more than one chunk.
class _ChunkReader {
  _ChunkReader(this._chunks);

  final StreamIterator<List<int>> _chunks;
  Uint8List _pending = Uint8List(0);

  /// How many bytes [read] and [skip] have taken.
  int consumed = 0;

  /// Tops the pending bytes up to at least [n]; false at the end.
  Future<bool> _fill(int n) async {
    while (_pending.length < n) {
      if (!await _chunks.moveNext()) return false;
      _pending = Uint8List.fromList([..._pending, ..._chunks.current]);
    }
    return true;
  }

  /// The next [n] bytes, or null when the stream ends first. Only for
  /// headers: [n] is small.
  Future<Uint8List?> read(int n) async {
    if (!await _fill(n)) return null;
    final bytes = Uint8List.sublistView(_pending, 0, n);
    _pending = Uint8List.sublistView(_pending, n);
    consumed += n;
    return bytes;
  }

  /// Passes over the next [n] bytes without keeping them; false when the
  /// stream ends first.
  Future<bool> skip(int n) async {
    var left = n;
    while (left > _pending.length) {
      left -= _pending.length;
      consumed += _pending.length;
      _pending = Uint8List(0);
      if (!await _chunks.moveNext()) return false;
      _pending = Uint8List.fromList(_chunks.current);
    }
    _pending = Uint8List.sublistView(_pending, left);
    consumed += left;
    return true;
  }

  /// Up to [n] more bytes, in the stream's own chunks, the bytes already
  /// read ahead first.
  Stream<Uint8List> rest(int n) async* {
    var left = n;
    var block = _pending;
    _pending = Uint8List(0);
    while (left > 0) {
      if (block.isEmpty) {
        if (!await _chunks.moveNext()) return;
        final current = _chunks.current;
        block = current is Uint8List ? current : Uint8List.fromList(current);
      }
      if (block.length > left) block = Uint8List.sublistView(block, 0, left);
      yield block;
      left -= block.length;
      block = Uint8List(0);
    }
  }

  Future<void> cancel() => _chunks.cancel();
}

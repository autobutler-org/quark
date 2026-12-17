// cspell:ignore ADPCM

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/wav_peaks.dart';

/// A WAV whose samples are [samples] (each from -1 to 1, channels
/// interleaved), written as [bits]-bit integers or, with [float], floats.
Uint8List wav(
  List<double> samples, {
  int channels = 1,
  int bits = 16,
  bool float = false,
  bool extensible = false,
  bool listChunk = false,
  int? dataSizeField,
}) {
  final bytesPerSample = bits ~/ 8;
  final data = ByteData(samples.length * bytesPerSample);
  for (final (i, s) in samples.indexed) {
    final at = i * bytesPerSample;
    if (float) {
      bits == 32
          ? data.setFloat32(at, s, Endian.little)
          : data.setFloat64(at, s, Endian.little);
      continue;
    }
    switch (bits) {
      case 8:
        data.setUint8(at, (s * 127 + 128).round());
      case 16:
        data.setInt16(at, (s * 32767).round(), Endian.little);
      case 24:
        final v = (s * 8388607).round();
        data.setUint8(at, v & 0xFF);
        data.setUint8(at + 1, (v >> 8) & 0xFF);
        data.setInt8(at + 2, v >> 16);
      default:
        data.setInt32(at, (s * 2147483647).round(), Endian.little);
    }
  }
  final out = BytesBuilder();
  void u32(int v) => out.add(
    (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List(),
  );
  void u16(int v) => out.add(
    (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List(),
  );
  final tag = float ? 3 : 1;
  out.add('RIFF'.codeUnits);
  u32(0);
  out.add('WAVE'.codeUnits);
  if (listChunk) {
    out.add('LIST'.codeUnits);
    u32(5);
    out.add([1, 2, 3, 4, 5, 0]); // odd size, padded
  }
  out.add('fmt '.codeUnits);
  u32(extensible ? 40 : 16);
  u16(extensible ? 0xFFFE : tag);
  u16(channels);
  u32(8000);
  u32(8000 * channels * bytesPerSample);
  u16(channels * bytesPerSample);
  u16(bits);
  if (extensible) {
    u16(22);
    u16(bits);
    u32(0);
    u16(tag);
    out.add(List.filled(14, 0));
  }
  out.add('data'.codeUnits);
  u32(dataSizeField ?? data.lengthInBytes);
  out.add(data.buffer.asUint8List());
  return out.takeBytes();
}

/// [bytes] as a stream of [size]-byte chunks, so frames straddle them.
Stream<List<int>> chunked(Uint8List bytes, [int size = 7]) async* {
  for (var at = 0; at < bytes.length; at += size) {
    yield bytes.sublist(at, (at + size).clamp(0, bytes.length));
  }
}

void main() {
  /// A loud first half and a quiet second, alternating in sign.
  final halves = [
    for (var i = 0; i < 2048; i++) (i.isEven ? 1 : -1) * (i < 1024 ? 0.9 : 0.1),
  ];

  void expectHalves(Uint8List? peaks) {
    expect(peaks, isNotNull);
    expect(peaks, hasLength(WavPeaks.count));
    expect(peaks!.first, closeTo(230, 4));
    expect(peaks.last, closeTo(26, 4));
  }

  test('measures integer PCM of every width across odd chunks', () async {
    for (final bits in [8, 16, 24, 32]) {
      expectHalves(await WavPeaks.measure(chunked(wav(halves, bits: bits))));
    }
  });

  test(
    'measures floats, the extensible header, and skips other chunks',
    () async {
      expectHalves(
        await WavPeaks.measure(chunked(wav(halves, float: true, bits: 32))),
      );
      expectHalves(
        await WavPeaks.measure(chunked(wav(halves, float: true, bits: 64))),
      );
      expectHalves(
        await WavPeaks.measure(chunked(wav(halves, extensible: true))),
      );
      expectHalves(
        await WavPeaks.measure(chunked(wav(halves, listChunk: true), 64)),
      );
    },
  );

  test('takes the loudest channel of each frame', () async {
    // Left silent, right loud: interleaved.
    final stereo = [for (var i = 0; i < 2048; i++) i.isEven ? 0.0 : 0.5];
    final peaks = await WavPeaks.measure(chunked(wav(stereo, channels: 2), 5));
    expect(peaks, everyElement(closeTo(128, 2)));
  });

  test('a short recording gives one peak per frame', () async {
    final peaks = await WavPeaks.measure(chunked(wav([0.5, -1, 0])));
    expect(peaks, [128, 255, 0]);
  });

  test('a data size never filled in is read to the end of the file', () async {
    final bytes = wav(halves, dataSizeField: 0xFFFFFFFF);
    expectHalves(await WavPeaks.measure(chunked(bytes), length: bytes.length));
  });

  test('anything but readable PCM measures to null', () async {
    final compressed = wav(halves)..[20] = 2; // ADPCM's tag
    for (final bytes in [
      Uint8List.fromList('not a wav at all, just text'.codeUnits),
      compressed,
      wav(const []),
      Uint8List(0),
    ]) {
      expect(await WavPeaks.measure(chunked(bytes)), isNull);
    }
  });

  test('a canceled measurement stops and gives nothing', () async {
    var chunks = 0;
    final source = chunked(wav(halves)).map((chunk) {
      chunks++;
      return chunk;
    });
    final peaks = await WavPeaks.measure(source, canceled: () => chunks > 10);
    expect(peaks, isNull);
    expect(chunks, lessThan(20));
  });
}

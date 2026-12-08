import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/jpeg_exif.dart';

/// A big-endian ISO-BMFF box of [type] around [body].
List<int> _box(String type, List<int> body) => [
  ..._u32(8 + body.length),
  ...ascii.encode(type),
  ...body,
];

List<int> _u16(int v) => [(v >> 8) & 0xff, v & 0xff];
List<int> _u32(int v) => [..._u16(v >> 16), ..._u16(v & 0xffff)];

/// A little-endian TIFF block with IFD0 holding Orientation [orientation]
/// and DateTime "2024:05:06 07:08:09".
Uint8List _tiff({int orientation = 6}) {
  final date = ascii.encode('2024:05:06 07:08:09\x00'); // 20 bytes
  List<int> le16(int v) => [v & 0xff, (v >> 8) & 0xff];
  List<int> le32(int v) => [...le16(v & 0xffff), ...le16(v >> 16)];
  const ifdOffset = 8;
  const entries = 2;
  const dateOffset = ifdOffset + 2 + entries * 12 + 4;
  return Uint8List.fromList([
    ...ascii.encode('II'), ...le16(42), ...le32(ifdOffset),
    ...le16(entries),
    // Orientation, SHORT, 1, value in place.
    ...le16(0x0112), ...le16(3), ...le32(1), ...le16(orientation), 0, 0,
    // DateTime, ASCII, 20, at dateOffset.
    ...le16(0x0132), ...le16(2), ...le32(date.length), ...le32(dateOffset),
    ...le32(0),
    ...date,
  ]);
}

/// A HEIC skeleton: ftyp, a meta box whose iinf names item 2 as Exif and
/// whose iloc points it at [exifPayload] inside mdat, split in two extents
/// when [split].
Uint8List _heic(Uint8List tiff, {bool split = false}) {
  // Exif item data: a 4-byte offset to the TIFF header, here 6 bytes of
  // "Exif\0\0" in front of it.
  final payload = [..._u32(6), ...ascii.encode('Exif'), 0, 0, ...tiff];
  final ftyp = _box('ftyp', [...ascii.encode('heic'), ..._u32(0)]);
  List<int> infe(int id, String type) => _box('infe', [
    2,
    0,
    0,
    0,
    ..._u16(id),
    ..._u16(0),
    ...ascii.encode(type),
  ]);
  final iinf = _box('iinf', [
    0, 0, 0, 0, ..._u16(2), //
    ...infe(1, 'hvc1'),
    ...infe(2, 'Exif'),
  ]);
  List<int> iloc(int mdatData) {
    final half = payload.length ~/ 2;
    final extents = split
        ? [
            [mdatData, half],
            [mdatData + half, payload.length - half],
          ]
        : [
            [mdatData, payload.length],
          ];
    return _box('iloc', [
      0, 0, 0, 0, // version 0
      0x44, 0x00, // offset_size 4, length_size 4, base_offset_size 0
      ..._u16(2),
      ..._u16(1), ..._u16(0), ..._u16(1), ..._u32(mdatData), ..._u32(0),
      ..._u16(2), ..._u16(0), ..._u16(extents.length),
      for (final e in extents) ...[..._u32(e[0]), ..._u32(e[1])],
    ]);
  }

  // The iloc size does not depend on the offsets, so measure it first.
  final ilocLength = iloc(0).length;
  final metaLength = 8 + 4 + iinf.length + ilocLength;
  final mdatData = ftyp.length + metaLength + 8;
  final meta = _box('meta', [0, 0, 0, 0, ...iinf, ...iloc(mdatData)]);
  return Uint8List.fromList([...ftyp, ...meta, ..._box('mdat', payload)]);
}

/// SOI, a JFIF APP0, a stand-in scan, EOI.
final _jpeg = Uint8List.fromList([
  0xff, 0xd8, //
  0xff, 0xe0, 0x00, 0x10, ...ascii.encode('JFIF'), 0, 1, 1, 0, 0, 1, 0, 1, 0, 0,
  0xff, 0xda, 0x00, 0x02, 0x11, 0x22,
  0xff, 0xd9,
]);

/// A little-endian TIFF block like a camera writes: IFD0 with Make "Canon",
/// Orientation 6, an EXIF IFD pointer and a GPS IFD pointer, then an EXIF
/// IFD with DateTimeOriginal and LensModel "RF50", and a GPS IFD with
/// GPSLatitudeRef "N" and GPSLatitude 47/1 3/1 5/1.
Uint8List _cameraTiff() {
  List<int> le16(int v) => [v & 0xff, (v >> 8) & 0xff];
  List<int> le32(int v) => [...le16(v & 0xffff), ...le16(v >> 16)];
  List<int> entry(int tag, int type, int count, List<int> value) => [
    ...le16(tag),
    ...le16(type),
    ...le32(count),
    ...value,
  ];
  final make = ascii.encode('Canon\x00'); // 6 bytes
  final date = ascii.encode('2024:05:06 07:08:09\x00'); // 20 bytes
  final lens = ascii.encode('RF50\x00\x00'); // 6 bytes
  final latitude = [
    for (final v in [47, 3, 5]) ...[...le32(v), ...le32(1)],
  ];
  const ifd0 = 8;
  const ifd0Size = 2 + 4 * 12 + 4;
  const makeAt = ifd0 + ifd0Size; // 62
  const exifIfd = makeAt + 6; // 68
  const exifSize = 2 + 2 * 12 + 4;
  const dateAt = exifIfd + exifSize; // 98
  const lensAt = dateAt + 20; // 118
  const gpsIfd = lensAt + 6; // 124
  const gpsSize = 2 + 2 * 12 + 4;
  const latitudeAt = gpsIfd + gpsSize; // 154
  return Uint8List.fromList([
    ...ascii.encode('II'),
    ...le16(42),
    ...le32(ifd0),
    ...le16(4),
    ...entry(0x010F, 2, 6, le32(makeAt)),
    ...entry(0x0112, 3, 1, [...le16(6), 0, 0]),
    ...entry(0x8769, 4, 1, le32(exifIfd)),
    ...entry(0x8825, 4, 1, le32(gpsIfd)),
    ...le32(0),
    ...make,
    ...le16(2),
    ...entry(0x9003, 2, 20, le32(dateAt)),
    ...entry(0xA434, 2, 6, le32(lensAt)),
    ...le32(0),
    ...date,
    ...lens,
    ...le16(2),
    ...entry(0x0001, 2, 2, [...ascii.encode('N'), 0, 0, 0]),
    ...entry(0x0002, 5, 3, le32(latitudeAt)),
    ...le32(0),
    ...latitude,
  ]);
}

/// A little-endian TIFF block with IFD0 carrying Orientation and chaining to
/// IFD1, which holds Make "Canon", an EXIF IFD pointer and a GPS IFD pointer.
Uint8List _chainedIfd1Tiff() {
  List<int> le16(int v) => [v & 0xff, (v >> 8) & 0xff];
  List<int> le32(int v) => [...le16(v & 0xffff), ...le16(v >> 16)];
  List<int> entry(int tag, int type, int count, List<int> value) => [
    ...le16(tag),
    ...le16(type),
    ...le32(count),
    ...value,
  ];
  final make = ascii.encode('Canon\x00'); // 6 bytes
  final date = ascii.encode('2024:05:06 07:08:09\x00'); // 20 bytes
  final lens = ascii.encode('RF50\x00\x00'); // 6 bytes
  final latitude = [
    for (final v in [47, 3, 5]) ...[...le32(v), ...le32(1)],
  ];
  const ifd0 = 8;
  const ifd0Size = 2 + 1 * 12 + 4; // 18
  const ifd1 = ifd0 + ifd0Size; // 26
  const ifd1Size = 2 + 3 * 12 + 4; // 42
  const makeAt = ifd1 + ifd1Size; // 68
  const exifIfd = makeAt + 6; // 74
  const exifSize = 2 + 2 * 12 + 4; // 30
  const dateAt = exifIfd + exifSize; // 104
  const lensAt = dateAt + 20; // 124
  const gpsIfd = lensAt + 6; // 130
  const gpsSize = 2 + 2 * 12 + 4; // 30
  const latitudeAt = gpsIfd + gpsSize; // 160
  return Uint8List.fromList([
    ...ascii.encode('II'),
    ...le16(42),
    ...le32(ifd0),
    ...le16(1),
    ...entry(0x0112, 3, 1, [...le16(6), 0, 0]),
    ...le32(ifd1),
    ...le16(3),
    ...entry(0x010F, 2, 6, le32(makeAt)),
    ...entry(0x8769, 4, 1, le32(exifIfd)),
    ...entry(0x8825, 4, 1, le32(gpsIfd)),
    ...le32(0),
    ...make,
    ...le16(2),
    ...entry(0x9003, 2, 20, le32(dateAt)),
    ...entry(0xA434, 2, 6, le32(lensAt)),
    ...le32(0),
    ...date,
    ...lens,
    ...le16(2),
    ...entry(0x0001, 2, 2, [...ascii.encode('N'), 0, 0, 0]),
    ...entry(0x0002, 5, 3, le32(latitudeAt)),
    ...le32(0),
    ...latitude,
  ]);
}

/// Big-endian (`MM`) equivalent of [_cameraTiff].
Uint8List _bigEndianCameraTiff() {
  List<int> entry(int tag, int type, int count, List<int> value) => [
    ..._u16(tag),
    ..._u16(type),
    ..._u32(count),
    ...value,
  ];
  final make = ascii.encode('Canon\x00'); // 6 bytes
  final date = ascii.encode('2024:05:06 07:08:09\x00'); // 20 bytes
  final lens = ascii.encode('RF50\x00\x00'); // 6 bytes
  final latitude = [
    for (final v in [47, 3, 5]) ...[..._u32(v), ..._u32(1)],
  ];
  const ifd0 = 8;
  const ifd0Size = 2 + 4 * 12 + 4;
  const makeAt = ifd0 + ifd0Size; // 62
  const exifIfd = makeAt + 6; // 68
  const exifSize = 2 + 2 * 12 + 4;
  const dateAt = exifIfd + exifSize; // 98
  const lensAt = dateAt + 20; // 118
  const gpsIfd = lensAt + 6; // 124
  const gpsSize = 2 + 2 * 12 + 4;
  const latitudeAt = gpsIfd + gpsSize; // 154
  return Uint8List.fromList([
    ...ascii.encode('MM'),
    ..._u16(42),
    ..._u32(ifd0),
    ..._u16(4),
    ...entry(0x010F, 2, 6, _u32(makeAt)),
    ...entry(0x0112, 3, 1, [..._u16(6), 0, 0]),
    ...entry(0x8769, 4, 1, _u32(exifIfd)),
    ...entry(0x8825, 4, 1, _u32(gpsIfd)),
    ..._u32(0),
    ...make,
    ..._u16(2),
    ...entry(0x9003, 2, 20, _u32(dateAt)),
    ...entry(0xA434, 2, 6, _u32(lensAt)),
    ..._u32(0),
    ...date,
    ...lens,
    ..._u16(2),
    ...entry(0x0001, 2, 2, [...ascii.encode('N'), 0, 0, 0]),
    ...entry(0x0002, 5, 3, _u32(latitudeAt)),
    ..._u32(0),
    ...latitude,
  ]);
}

/// A little-endian TIFF block with [count] chained empty IFDs; the last one's
/// next-IFD pointer is [tailNext].
Uint8List _emptyIfdChain(int count, {int tailNext = 0}) {
  List<int> le16(int v) => [v & 0xff, (v >> 8) & 0xff];
  List<int> le32(int v) => [...le16(v & 0xffff), ...le16(v >> 16)];
  const ifdSize = 2 + 4;
  return Uint8List.fromList([
    ...ascii.encode('II'),
    ...le16(42),
    ...le32(8),
    for (var i = 0; i < count; i++) ...[
      ...le16(0),
      ...le32(i + 1 < count ? 8 + (i + 1) * ifdSize : tailNext),
    ],
  ]);
}

/// The tags of the IFD at [offset] in [tiff].
List<int> _tags(Uint8List tiff, int offset, {Endian endian = Endian.little}) {
  final data = ByteData.sublistView(tiff);
  final count = data.getUint16(offset, endian);
  return [
    for (var i = 0; i < count; i++) data.getUint16(offset + 2 + i * 12, endian),
  ];
}

/// Whether [needle] appears anywhere in [haystack].
bool _contains(Uint8List haystack, List<int> needle) {
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var match = true;
    for (var j = 0; j < needle.length && match; j++) {
      match = haystack[i + j] == needle[j];
    }
    if (match) return true;
  }
  return false;
}

void main() {
  group('heicExif (#4188)', () {
    test('returns the TIFF block of the Exif item', () {
      final tiff = _tiff();
      expect(heicExif(_heic(tiff)), tiff);
    });

    test('joins an item stored in several extents', () {
      final tiff = _tiff();
      expect(heicExif(_heic(tiff, split: true)), tiff);
    });

    test('is null for a file that is not HEIC or has no Exif item', () {
      expect(heicExif(_jpeg), isNull);
      expect(heicExif(Uint8List(0)), isNull);
      final noExif = Uint8List.fromList(
        _box('ftyp', [...ascii.encode('heic'), ..._u32(0)]),
      );
      expect(heicExif(noExif), isNull);
    });

    test('is null rather than throwing on a truncated file', () {
      final heic = _heic(_tiff());
      for (var n = 0; n < heic.length; n += 7) {
        expect(
          () => heicExif(Uint8List.sublistView(heic, 0, n)),
          returnsNormally,
        );
      }
    });
  });

  group('jpegWithExif (#4188)', () {
    test('puts the EXIF in an APP1 right after SOI', () {
      final tiff = _tiff();
      final out = jpegWithExif(_jpeg, tiff);
      expect(out.sublist(0, 4), [0xff, 0xd8, 0xff, 0xe1]);
      final length = (out[4] << 8) | out[5];
      expect(length, 2 + 6 + tiff.length);
      expect(ascii.decode(out.sublist(6, 10)), 'Exif');
      // Everything after the original SOI follows unchanged.
      expect(out.sublist(4 + length), _jpeg.sublist(2));
    });

    test('resets the orientation, since the pixels are already upright', () {
      final out = jpegWithExif(_jpeg, _tiff(orientation: 6));
      final tiff = out.sublist(12);
      // IFD0's first entry is Orientation; its value sits at 8 + 2 + 8.
      expect(tiff[18] | (tiff[19] << 8), 1);
      // The date is carried as it was.
      expect(ascii.decode(tiff.sublist(38, 57)), '2024:05:06 07:08:09');
    });

    test('drops an EXIF APP1 the JPEG already carried', () {
      final once = jpegWithExif(_jpeg, _tiff());
      final twice = jpegWithExif(once, _tiff());
      expect(twice, once);
    });

    test('leaves a JPEG alone when the EXIF is too large for one segment', () {
      expect(jpegWithExif(_jpeg, Uint8List(70000)), _jpeg);
    });
  });

  group('exifWithout (#4496)', () {
    final latitude = [47, 0, 0, 0, 1, 0, 0, 0, 3, 0, 0, 0, 1, 0, 0, 0];

    test('removes the GPS IFD and keeps everything else in place', () {
      final tiff = _cameraTiff();
      final out = exifWithout(tiff, location: true, camera: false)!;

      expect(out.length, tiff.length);
      expect(_tags(out, 8), [0x010F, 0x0112, 0x8769]);
      expect(_tags(out, 68), [0x9003, 0xA434]);
      expect(_contains(out, latitude), isFalse);
      expect(_contains(out, ascii.encode('Canon')), isTrue);
      expect(_contains(out, ascii.encode('2024:05:06')), isTrue);
      // The input is left as it was.
      expect(_contains(tiff, latitude), isTrue);
    });

    test('with the camera option also removes make and lens', () {
      final out = exifWithout(_cameraTiff(), location: true, camera: true)!;

      expect(_tags(out, 8), [0x0112, 0x8769]);
      expect(_tags(out, 68), [0x9003]);
      expect(_contains(out, ascii.encode('Canon')), isFalse);
      expect(_contains(out, ascii.encode('RF50')), isFalse);
      expect(_contains(out, ascii.encode('2024:05:06')), isTrue);
    });

    test('camera alone keeps the location', () {
      final out = exifWithout(_cameraTiff(), location: false, camera: true)!;

      expect(_tags(out, 8), [0x0112, 0x8769, 0x8825]);
      expect(_contains(out, latitude), isTrue);
    });

    test('asked for nothing, gives the block back unchanged', () {
      final tiff = _cameraTiff();
      expect(exifWithout(tiff, location: false, camera: false), tiff);
    });

    test('a block it cannot walk is dropped, never written as it was', () {
      final tiff = _cameraTiff();
      // IFD0 claims more entries than the block holds.
      tiff[8] = 0xff;
      expect(exifWithout(tiff, location: true, camera: false), isNull);
      expect(
        exifWithout(
          Uint8List.fromList([1, 2, 3]),
          location: true,
          camera: false,
        ),
        isNull,
      );
    });

    test('walks chained IFD1 and strips GPS and camera tags from it', () {
      final tiff = _chainedIfd1Tiff();

      final noLocation = exifWithout(tiff, location: true, camera: false)!;
      expect(noLocation.length, tiff.length);
      expect(_tags(noLocation, 8), [0x0112]);
      expect(_tags(noLocation, 26), [0x010F, 0x8769]);
      expect(_tags(noLocation, 74), [0x9003, 0xA434]);
      expect(_contains(noLocation, latitude), isFalse);
      expect(_contains(noLocation, ascii.encode('Canon')), isTrue);
      expect(_contains(noLocation, ascii.encode('RF50')), isTrue);

      final stripped = exifWithout(tiff, location: true, camera: true)!;
      expect(stripped.length, tiff.length);
      expect(_tags(stripped, 8), [0x0112]);
      expect(_tags(stripped, 26), [0x8769]);
      expect(_tags(stripped, 74), [0x9003]);
      expect(_contains(stripped, latitude), isFalse);
      expect(_contains(stripped, ascii.encode('Canon')), isFalse);
      expect(_contains(stripped, ascii.encode('RF50')), isFalse);
      expect(_contains(stripped, ascii.encode('2024:05:06')), isTrue);
    });

    test('drops the block when a removed entry has an unknown TIFF type', () {
      final badMake = _cameraTiff();
      // Make (0x010F) is IFD0's first entry; its type sits at 8 + 2 + 2.
      badMake[12] = 99;
      badMake[13] = 0;
      expect(exifWithout(badMake, location: false, camera: true), isNull);

      final badGps = _cameraTiff();
      // GPSLatitude (0x0002) is GPS IFD's second entry at 124 + 2 + 12.
      badGps[140] = 99;
      badGps[141] = 0;
      expect(exifWithout(badGps, location: true, camera: false), isNull);
    });

    test('recognizes TIFF type 13 (IFD) with a 4-byte element width', () {
      List<int> le16(int v) => [v & 0xff, (v >> 8) & 0xff];
      List<int> le32(int v) => [...le16(v & 0xffff), ...le16(v >> 16)];
      List<int> entry(int tag, int type, int count, List<int> value) => [
        ...le16(tag),
        ...le16(type),
        ...le32(count),
        ...value,
      ];
      final marker = [0xde, 0xad, 0xbe, 0xef, 0xca, 0xfe, 0xba, 0xbe];
      const ifd0 = 8;
      const ifd0Size = 2 + 2 * 12 + 4; // 30
      const gpsIfd = ifd0 + ifd0Size; // 38
      const gpsSize = 2 + 1 * 12 + 4; // 18
      const payloadAt = gpsIfd + gpsSize; // 56
      final tiff = Uint8List.fromList([
        ...ascii.encode('II'),
        ...le16(42),
        ...le32(ifd0),
        ...le16(2),
        ...entry(0x0112, 3, 1, [...le16(6), 0, 0]),
        // GPS IFD pointer encoded with TIFF type 13 (IFD).
        ...entry(0x8825, 13, 1, le32(gpsIfd)),
        ...le32(0),
        ...le16(1),
        // Two IFD offsets (2 * 4 = 8 bytes) stored out-of-line at payloadAt.
        ...entry(0x0002, 13, 2, le32(payloadAt)),
        ...le32(0),
        ...marker,
      ]);

      final out = exifWithout(tiff, location: true, camera: false);
      expect(out, isNotNull);
      expect(_tags(out!, ifd0), [0x0112]);
      expect(out.sublist(payloadAt), List.filled(8, 0));
    });

    test('drops the block when the TIFF magic number is not 42', () {
      final tiff = _cameraTiff();
      // Magic 43 (BigTIFF) instead of 42.
      tiff[2] = 43;
      tiff[3] = 0;
      expect(exifWithout(tiff, location: true, camera: false), isNull);
    });

    test('drops the block on an IFD cycle or more than 8 chained IFDs', () {
      expect(
        exifWithout(
          _emptyIfdChain(1, tailNext: 8),
          location: true,
          camera: false,
        ),
        isNull,
      );
      expect(
        exifWithout(
          _emptyIfdChain(2, tailNext: 8),
          location: true,
          camera: false,
        ),
        isNull,
      );
      expect(
        exifWithout(_emptyIfdChain(8), location: true, camera: false),
        isNotNull,
      );
      expect(
        exifWithout(_emptyIfdChain(9), location: true, camera: false),
        isNull,
      );
    });

    test('strips big-endian (MM) TIFF blocks', () {
      final bigLatitude = [0, 0, 0, 47, 0, 0, 0, 1, 0, 0, 0, 3, 0, 0, 0, 1];
      final tiff = _bigEndianCameraTiff();

      final noLocation = exifWithout(tiff, location: true, camera: false)!;
      expect(noLocation.length, tiff.length);
      expect(_tags(noLocation, 8, endian: Endian.big), [
        0x010F,
        0x0112,
        0x8769,
      ]);
      expect(_tags(noLocation, 68, endian: Endian.big), [0x9003, 0xA434]);
      expect(_contains(noLocation, bigLatitude), isFalse);
      expect(_contains(noLocation, ascii.encode('Canon')), isTrue);
      expect(_contains(noLocation, ascii.encode('2024:05:06')), isTrue);

      final stripped = exifWithout(tiff, location: true, camera: true)!;
      expect(_tags(stripped, 8, endian: Endian.big), [0x0112, 0x8769]);
      expect(_tags(stripped, 68, endian: Endian.big), [0x9003]);
      expect(_contains(stripped, bigLatitude), isFalse);
      expect(_contains(stripped, ascii.encode('Canon')), isFalse);
      expect(_contains(stripped, ascii.encode('RF50')), isFalse);
      expect(_contains(stripped, ascii.encode('2024:05:06')), isTrue);
    });
  });
}

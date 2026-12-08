import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/photo_jpeg_download.dart';

List<int> _u16(int v) => [(v >> 8) & 0xff, v & 0xff];
List<int> _u32(int v) => [..._u16(v >> 16), ..._u16(v & 0xffff)];

List<int> _box(String type, List<int> body) => [
  ..._u32(8 + body.length),
  ...ascii.encode(type),
  ...body,
];

/// A minimal HEIC wrapping [tiff] as its `Exif` item so [heicExif] reads it.
Uint8List _heicWithExif(Uint8List tiff) {
  final payload = [..._u32(6), ...ascii.encode('Exif'), 0, 0, ...tiff];
  final ftyp = _box('ftyp', [...ascii.encode('heic'), ..._u32(0)]);
  final iinf = _box('iinf', [
    0,
    0,
    0,
    0,
    ..._u16(1),
    ..._box('infe', [
      2,
      0,
      0,
      0,
      ..._u16(2),
      ..._u16(0),
      ...ascii.encode('Exif'),
    ]),
  ]);
  List<int> iloc(int mdatData) => _box('iloc', [
    0,
    0,
    0,
    0,
    0x44,
    0x00,
    ..._u16(1),
    ..._u16(2),
    ..._u16(0),
    ..._u16(1),
    ..._u32(mdatData),
    ..._u32(payload.length),
  ]);
  final metaLength = 8 + 4 + iinf.length + iloc(0).length;
  final mdatData = ftyp.length + metaLength + 8;
  final meta = _box('meta', [0, 0, 0, 0, ...iinf, ...iloc(mdatData)]);
  return Uint8List.fromList([...ftyp, ...meta, ..._box('mdat', payload)]);
}

/// A little-endian TIFF with Make "Canon", Orientation 6, an EXIF IFD holding
/// DateTimeOriginal and LensModel "RF50", and a GPS IFD holding a latitude.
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
  const makeAt = ifd0 + 2 + 4 * 12 + 4; // 62
  const exifIfd = makeAt + 6; // 68
  const dateAt = exifIfd + 2 + 2 * 12 + 4; // 98
  const lensAt = dateAt + 20; // 118
  const gpsIfd = lensAt + 6; // 124
  const latitudeAt = gpsIfd + 2 + 2 * 12 + 4; // 154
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

/// #4188: "Download as JPEG" fetches the original, converts it on this
/// device, and saves the JPEG; when the device cannot convert it, the
/// original is saved instead and the caller is told so.
void main() {
  final heic = Uint8List.fromList([1, 2, 3]);
  final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]);

  test('saves the converted JPEG under a .jpg name', () async {
    final saved = <(String, Uint8List)>[];
    final outcome = await downloadPhotoAsJpeg(
      path: 'Photos/IMG_0001.HEIC',
      serial: 'sd1',
      name: 'IMG_0001.HEIC',
      fetch: (path, {serial}) async {
        expect(path, 'Photos/IMG_0001.HEIC');
        expect(serial, 'sd1');
        return heic;
      },
      convert: (name, bytes) async => bytes == heic ? jpeg : null,
      save: (bytes, name) async {
        saved.add((name, bytes));
        return '/downloads/$name';
      },
    );
    expect(outcome.converted, isTrue);
    expect(outcome.fileName, 'IMG_0001.jpg');
    expect(outcome.savedAt, '/downloads/IMG_0001.jpg');
    expect(saved.single.$1, 'IMG_0001.jpg');
    // A HEIC without an Exif item has nothing to carry over.
    expect(saved.single.$2, jpeg);
  });

  test('saves the original, byte for byte, when it cannot convert', () async {
    final saved = <(String, Uint8List)>[];
    final outcome = await downloadPhotoAsJpeg(
      path: 'IMG_0002.heif',
      serial: null,
      name: 'IMG_0002.heif',
      fetch: (path, {serial}) async => heic,
      convert: (name, bytes) async => null,
      save: (bytes, name) async {
        saved.add((name, bytes));
        return name;
      },
    );
    expect(outcome.converted, isFalse);
    expect(outcome.fileName, 'IMG_0002.heif');
    expect(saved.single, ('IMG_0002.heif', heic));
  });

  test('a canceled save is reported as nothing saved', () async {
    final outcome = await downloadPhotoAsJpeg(
      path: 'a.heic',
      serial: null,
      name: 'a.heic',
      fetch: (path, {serial}) async => heic,
      convert: (name, bytes) async => jpeg,
      save: (bytes, name) async => null,
    );
    expect(outcome.savedAt, isNull);
  });

  test('jpegFileName swaps any extension for .jpg', () {
    expect(jpegFileName('IMG_0001.HEIC'), 'IMG_0001.jpg');
    expect(jpegFileName('a.b.heif'), 'a.b.jpg');
    expect(jpegFileName('IMG_0003'), 'IMG_0003.jpg');
  });

  test('offersJpegDownload is only for HEIC and HEIF', () {
    expect(offersJpegDownload('IMG.HEIC', canConvert: true), isTrue);
    expect(offersJpegDownload('IMG.heif', canConvert: true), isTrue);
    expect(offersJpegDownload('IMG.jpg', canConvert: true), isFalse);
    expect(offersJpegDownload('IMG.dng', canConvert: true), isFalse);
  });

  test('offersJpegDownload is never on a device that cannot convert', () {
    expect(offersJpegDownload('IMG.HEIC', canConvert: false), isFalse);
  });

  group('the remembered format (#4188)', () {
    const original = PhotoDownloadFormat.original;
    const compatible = PhotoDownloadFormat.compatible;

    test('Download converts a HEIC only under Most compatible', () {
      expect(
        downloadsAsJpeg('IMG.HEIC', format: compatible, canConvert: true),
        isTrue,
      );
      expect(
        downloadsAsJpeg('IMG.HEIC', format: original, canConvert: true),
        isFalse,
      );
    });

    test('Download leaves every other file as stored', () {
      expect(
        downloadsAsJpeg('IMG.jpg', format: compatible, canConvert: true),
        isFalse,
      );
      expect(
        downloadsAsJpeg('IMG.HEIC', format: compatible, canConvert: false),
        isFalse,
      );
    });

    test('the entry beside Download names the format it does not save', () {
      expect(
        otherFormatDownloadLabel('IMG.HEIC', format: original),
        'Download as JPEG',
      );
      expect(
        otherFormatDownloadLabel('IMG.HEIC', format: compatible),
        'Download as HEIC',
      );
      expect(
        otherFormatDownloadLabel('IMG.heif', format: compatible),
        'Download as HEIF',
      );
    });

    test('an account that never chose downloads the original', () {
      expect(PhotoDownloadFormat.parse(null), isNull);
      expect(PhotoDownloadFormat.parse('jpeg'), isNull);
      expect(PhotoDownloadFormat.parse('compatible'), compatible);
    });
  });

  group('EXIF stripping (#4496)', () {
    final latitude = [47, 0, 0, 0, 1, 0, 0, 0, 3, 0, 0, 0, 1, 0, 0, 0];
    final settings = AppSettings.instance;

    tearDown(() {
      settings.removeDownloadLocation.value = DownloadStrip.defaults.location;
      settings.removeDownloadCamera.value = DownloadStrip.defaults.camera;
    });

    Future<Uint8List> runDownload(
      Uint8List original, {
      DownloadStrip? strip,
    }) async {
      late Uint8List savedBytes;
      final outcome = await downloadPhotoAsJpeg(
        path: 'Photos/IMG_0010.HEIC',
        serial: null,
        name: 'IMG_0010.HEIC',
        strip: strip,
        fetch: (path, {serial}) async => original,
        convert: (name, bytes) async => jpeg,
        save: (bytes, name) async {
          savedBytes = bytes;
          return '/downloads/$name';
        },
      );
      expect(outcome.converted, isTrue);
      return savedBytes;
    }

    test('uses AppSettings.instance.downloadStrip by default', () async {
      final original = _heicWithExif(_cameraTiff());

      // Defaults: location removed, camera details kept.
      final defaultOut = await runDownload(original);
      expect(defaultOut.sublist(0, 4), [0xff, 0xd8, 0xff, 0xe1]);
      expect(_contains(defaultOut, latitude), isFalse);
      expect(_contains(defaultOut, ascii.encode('Canon')), isTrue);
      expect(_contains(defaultOut, ascii.encode('RF50')), isTrue);
      expect(_contains(defaultOut, ascii.encode('2024:05:06')), isTrue);

      // Toggling the account's camera setting strips camera details too.
      settings.removeDownloadCamera.value = true;
      final noCameraOut = await runDownload(original);
      expect(_contains(noCameraOut, latitude), isFalse);
      expect(_contains(noCameraOut, ascii.encode('Canon')), isFalse);
      expect(_contains(noCameraOut, ascii.encode('RF50')), isFalse);
      expect(_contains(noCameraOut, ascii.encode('2024:05:06')), isTrue);
    });

    test('honors an explicit strip override over AppSettings', () async {
      final original = _heicWithExif(_cameraTiff());
      settings.removeDownloadLocation.value = true;
      settings.removeDownloadCamera.value = false;

      final keepAll = await runDownload(
        original,
        strip: const DownloadStrip(location: false, camera: false),
      );
      expect(_contains(keepAll, latitude), isTrue);
      expect(_contains(keepAll, ascii.encode('Canon')), isTrue);
      expect(_contains(keepAll, ascii.encode('RF50')), isTrue);

      final cameraOnly = await runDownload(
        original,
        strip: const DownloadStrip(location: false, camera: true),
      );
      expect(_contains(cameraOnly, latitude), isTrue);
      expect(_contains(cameraOnly, ascii.encode('Canon')), isFalse);
      expect(_contains(cameraOnly, ascii.encode('RF50')), isFalse);

      final stripAll = await runDownload(
        original,
        strip: const DownloadStrip(location: true, camera: true),
      );
      expect(_contains(stripAll, latitude), isFalse);
      expect(_contains(stripAll, ascii.encode('Canon')), isFalse);
      expect(_contains(stripAll, ascii.encode('RF50')), isFalse);
      expect(_contains(stripAll, ascii.encode('2024:05:06')), isTrue);
    });

    test('drops malformed EXIF whole when exifWithout returns null', () async {
      final truncated = _cameraTiff();
      // IFD0 claims more entries than the block holds.
      truncated[8] = 0xff;
      final truncatedOut = await runDownload(_heicWithExif(truncated));
      expect(truncatedOut, jpeg);
      expect(_contains(truncatedOut, ascii.encode('Exif')), isFalse);
      expect(_contains(truncatedOut, latitude), isFalse);

      final badMagic = _cameraTiff();
      // Invalid TIFF magic (43 instead of 42).
      badMagic[2] = 43;
      badMagic[3] = 0;
      final badMagicOut = await runDownload(_heicWithExif(badMagic));
      expect(badMagicOut, jpeg);
      expect(_contains(badMagicOut, ascii.encode('Exif')), isFalse);
      expect(_contains(badMagicOut, latitude), isFalse);
    });
  });
}

/// Carries a HEIC photo's EXIF over to the JPEG this device converted it to
/// (#4188), so "Download as JPEG" keeps the capture date and camera data.
///
/// The platform encoders that make the JPEG (`flutter_image_compress`, a
/// browser canvas) write pixels only. [heicExif] reads the TIFF block of the
/// HEIC's `Exif` item, and [jpegWithExif] writes it back into the JPEG as an
/// APP1 segment with the orientation reset, because the encoder has already
/// turned the pixels upright. [exifWithout] takes the location and camera
/// details out of that block first when the account removes them (#4496).
///
/// All work on bytes already in memory: a HEIC is a few megabytes, and the
/// conversion needs it whole anyway. None throws on a malformed file.
library;

import 'dart:convert';
import 'dart:typed_data';

/// The TIFF block (starting `II*\0` or `MM\0*`) of the `Exif` item in the
/// HEIC or HEIF [heic], or null when there is none or the file cannot be
/// read.
Uint8List? heicExif(Uint8List heic) {
  try {
    return _heicExif(ByteData.sublistView(heic), heic);
  } on RangeError {
    return null;
  } on FormatException {
    return null;
  }
}

/// [jpeg] with [tiff], a TIFF-format EXIF block, as its APP1 segment right
/// after SOI. Any EXIF APP1 it carried is dropped, and the copy's
/// Orientation is set to 1 (upright). A [tiff] too large for one segment,
/// or a [jpeg] that does not start with SOI, gives back [jpeg] unchanged.
Uint8List jpegWithExif(Uint8List jpeg, Uint8List tiff) {
  const header = 6; // "Exif\0\0"
  final segmentLength = 2 + header + tiff.length;
  if (segmentLength > 0xffff ||
      jpeg.length < 2 ||
      jpeg[0] != 0xff ||
      jpeg[1] != 0xd8) {
    return jpeg;
  }
  final exif = Uint8List.fromList(tiff);
  _setUpright(exif);
  final rest = _withoutExifSegments(jpeg);
  return Uint8List.fromList([
    0xff, 0xd8, 0xff, 0xe1, //
    segmentLength >> 8, segmentLength & 0xff,
    ..._exifHeader,
    ...exif,
    ...rest,
  ]);
}

final _exifHeader = [...ascii.encode('Exif'), 0, 0];

/// A copy of [tiff], a TIFF-format EXIF block, without the metadata a photo
/// leaving the Quark should lose (#4496), as `photoutil.StripMetadata` does
/// on the Quark for the files it serves: with [location] the GPS IFD and its
/// pointer, and with [camera] the make, model, maker note, lens, serial
/// numbers and owner name, from IFD0, any chained IFD and the EXIF IFD.
///
/// The removed entries' values are zeroed and the kept ones moved up in
/// place, so the block keeps its length and every other offset in it holds.
/// Returns null when [tiff] cannot be walked: a block that cannot be vouched
/// for is dropped rather than written with the location still in it.
Uint8List? exifWithout(
  Uint8List tiff, {
  required bool location,
  required bool camera,
}) {
  final copy = Uint8List.fromList(tiff);
  if (!location && !camera) return copy;
  try {
    _stripTiff(copy, location: location, camera: camera);
    return copy;
  } on RangeError {
    return null;
  } on FormatException {
    return null;
  }
}

const _tagExifIfd = 0x8769;
const _tagGpsIfd = 0x8825;

/// The camera tags [exifWithout] removes, the Quark's `cameraTags`.
const _cameraTags = {
  0x010F, // Make
  0x0110, // Model
  0x927C, // MakerNote
  0xA430, // CameraOwnerName
  0xA431, // BodySerialNumber
  0xA432, // LensSpecification
  0xA433, // LensMake
  0xA434, // LensModel
  0xA435, // LensSerialNumber
  0xC62F, // CameraSerialNumber (DNG)
};

/// The size in bytes of one value of each TIFF field type.
const _typeSizes = {
  1: 1,
  2: 1,
  3: 2,
  4: 4,
  5: 8,
  6: 1,
  7: 1,
  8: 2,
  9: 4,
  10: 8,
  11: 4,
  12: 8,
  13: 4,
};

void _stripTiff(
  Uint8List tiff, {
  required bool location,
  required bool camera,
}) {
  if (tiff.length < 8) throw const FormatException('short TIFF header');
  final data = ByteData.sublistView(tiff);
  final endian = switch ((tiff[0], tiff[1])) {
    (0x49, 0x49) => Endian.little,
    (0x4d, 0x4d) => Endian.big,
    _ => throw const FormatException('not a TIFF block'),
  };
  if (data.getUint16(2, endian) != 42) {
    throw const FormatException('not a TIFF block');
  }
  bool removes(int tag) =>
      (location && tag == _tagGpsIfd) || (camera && _cameraTags.contains(tag));
  final seen = <int>{};
  for (var ifd = data.getUint32(4, endian); ifd != 0;) {
    if (!seen.add(ifd) || seen.length > 8) {
      throw const FormatException('invalid IFD chain');
    }
    final entries = _entries(data, ifd, endian);
    final next = data.getUint32(ifd + 2 + entries.length * 12, endian);
    final pointers = [
      for (final entry in entries)
        (data.getUint16(entry, endian), data.getUint32(entry + 8, endian)),
    ];
    for (final (tag, target) in pointers) {
      if (location && tag == _tagGpsIfd) {
        _zeroIfd(tiff, data, target, endian);
      } else if (camera && tag == _tagExifIfd) {
        _removeEntries(tiff, data, target, endian, _cameraTags.contains);
      }
    }
    _removeEntries(tiff, data, ifd, endian, removes);
    ifd = next;
  }
}

/// The offsets of the entries of the IFD at [ifd]. Throws a [RangeError]
/// when the table runs past the block.
List<int> _entries(ByteData data, int ifd, Endian endian) {
  final count = data.getUint16(ifd, endian);
  RangeError.checkValueInInterval(
    ifd + 2 + count * 12 + 4,
    0,
    data.lengthInBytes,
  );
  return [for (var i = 0; i < count; i++) ifd + 2 + i * 12];
}

/// Zeroes the value the entry at [entry] keeps outside itself, if any.
void _zeroValue(Uint8List tiff, ByteData data, int entry, Endian endian) {
  final typeSize = _typeSizes[data.getUint16(entry + 2, endian)];
  if (typeSize == null) throw const FormatException('unknown TIFF type');
  final size = typeSize * data.getUint32(entry + 4, endian);
  if (size <= 4) return;
  final offset = data.getUint32(entry + 8, endian);
  RangeError.checkValueInInterval(offset + size, 0, tiff.length);
  tiff.fillRange(offset, offset + size, 0);
}

/// Zeroes the IFD at [ifd] whole: its values and its table.
void _zeroIfd(Uint8List tiff, ByteData data, int ifd, Endian endian) {
  final entries = _entries(data, ifd, endian);
  for (final entry in entries) {
    _zeroValue(tiff, data, entry, endian);
  }
  tiff.fillRange(ifd, ifd + 2 + entries.length * 12 + 4, 0);
}

/// Removes from the IFD at [ifd] each entry whose tag [removes] says goes:
/// its value is zeroed, the kept entries move up, the count and the next-IFD
/// pointer follow them, and the freed slots are zeroed.
void _removeEntries(
  Uint8List tiff,
  ByteData data,
  int ifd,
  Endian endian,
  bool Function(int tag) removes,
) {
  final entries = _entries(data, ifd, endian);
  final next = data.getUint32(ifd + 2 + entries.length * 12, endian);
  final kept = <Uint8List>[];
  for (final entry in entries) {
    if (removes(data.getUint16(entry, endian))) {
      _zeroValue(tiff, data, entry, endian);
    } else {
      kept.add(Uint8List.fromList(tiff.sublist(entry, entry + 12)));
    }
  }
  if (kept.length == entries.length) return;
  final end = ifd + 2 + entries.length * 12 + 4;
  data.setUint16(ifd, kept.length, endian);
  for (var i = 0; i < kept.length; i++) {
    tiff.setRange(ifd + 2 + i * 12, ifd + 14 + i * 12, kept[i]);
  }
  final pointer = ifd + 2 + kept.length * 12;
  data.setUint32(pointer, next, endian);
  tiff.fillRange(pointer + 4, end, 0);
}

Uint8List? _heicExif(ByteData data, Uint8List bytes) {
  final meta = _child(data, 0, data.lengthInBytes, 'meta');
  if (meta == null) return null;
  // meta is a full box: four bytes of version and flags before its children.
  final metaStart = meta.start + 4;
  final iinf = _child(data, metaStart, meta.end, 'iinf');
  final iloc = _child(data, metaStart, meta.end, 'iloc');
  if (iinf == null || iloc == null) return null;
  final id = _exifItemId(data, iinf);
  if (id == null) return null;
  final item = _itemBytes(data, bytes, iloc, id);
  if (item == null || item.length < 4) return null;
  final offset = 4 + ByteData.sublistView(item).getUint32(0);
  if (offset + 8 > item.length) return null;
  final tiff = Uint8List.sublistView(item, offset);
  final order = ascii.decode(tiff.sublist(0, 2), allowInvalid: true);
  return order == 'II' || order == 'MM' ? Uint8List.fromList(tiff) : null;
}

/// The extent of one box's body.
typedef _Box = ({int start, int end});

/// The body of the first box of [type] among the boxes in [from]..[to].
_Box? _child(ByteData data, int from, int to, String type) {
  var at = from;
  while (at + 8 <= to) {
    var size = data.getUint32(at);
    var header = 8;
    if (size == 1) {
      size = data.getUint32(at + 8) * 0x100000000 + data.getUint32(at + 12);
      header = 16;
    } else if (size == 0) {
      size = to - at;
    }
    if (size < header || at + size > to) return null;
    if (_fourCC(data, at + 4) == type) {
      return (start: at + header, end: at + size);
    }
    at += size;
  }
  return null;
}

String _fourCC(ByteData data, int at) =>
    String.fromCharCodes([for (var i = 0; i < 4; i++) data.getUint8(at + i)]);

/// The item ID `iinf` gives the `Exif` item.
int? _exifItemId(ByteData data, _Box iinf) {
  final version = data.getUint8(iinf.start);
  var at = iinf.start + 4 + (version == 0 ? 2 : 4);
  while (at < iinf.end) {
    final infe = _child(data, at, iinf.end, 'infe');
    if (infe == null) return null;
    final infeVersion = data.getUint8(infe.start);
    if (infeVersion >= 2) {
      var p = infe.start + 4;
      final id = infeVersion == 2 ? data.getUint16(p) : data.getUint32(p);
      p += (infeVersion == 2 ? 2 : 4) + 2; // ID, then protection index
      if (_fourCC(data, p) == 'Exif') return id;
    }
    at = infe.end;
  }
  return null;
}

/// The bytes `iloc` places item [id] at, its extents joined. Only items
/// stored in the file itself (construction method 0) are read.
Uint8List? _itemBytes(ByteData data, Uint8List bytes, _Box iloc, int id) {
  var p = iloc.start;
  final version = data.getUint8(p);
  p += 4;
  final sizes = data.getUint16(p);
  p += 2;
  final offsetSize = sizes >> 12;
  final lengthSize = (sizes >> 8) & 0xf;
  final baseOffsetSize = (sizes >> 4) & 0xf;
  final indexSize = version == 0 ? 0 : sizes & 0xf;
  int read(int size) {
    final value = switch (size) {
      0 => 0,
      4 => data.getUint32(p),
      8 => data.getUint32(p) * 0x100000000 + data.getUint32(p + 4),
      _ => throw const FormatException('unsupported iloc field size'),
    };
    p += size;
    return value;
  }

  final itemCount = version < 2 ? data.getUint16(p) : data.getUint32(p);
  p += version < 2 ? 2 : 4;
  for (var i = 0; i < itemCount; i++) {
    final itemId = version < 2 ? data.getUint16(p) : data.getUint32(p);
    p += version < 2 ? 2 : 4;
    var method = 0;
    if (version > 0) {
      method = data.getUint16(p) & 0xf;
      p += 2;
    }
    p += 2; // data_reference_index
    final base = read(baseOffsetSize);
    final extentCount = data.getUint16(p);
    p += 2;
    final out = BytesBuilder(copy: false);
    for (var e = 0; e < extentCount; e++) {
      read(indexSize);
      final offset = base + read(offsetSize);
      final length = read(lengthSize);
      if (itemId == id) {
        if (offset + length > bytes.length) return null;
        out.add(Uint8List.sublistView(bytes, offset, offset + length));
      }
    }
    if (itemId == id) return method == 0 ? out.takeBytes() : null;
  }
  return null;
}

/// Sets IFD0's Orientation in the TIFF block [tiff] to 1, in place.
void _setUpright(Uint8List tiff) {
  if (tiff.length < 8) return;
  final data = ByteData.sublistView(tiff);
  final endian = tiff[0] == 0x49 ? Endian.little : Endian.big;
  final ifd = data.getUint32(4, endian);
  if (ifd + 2 > tiff.length) return;
  final count = data.getUint16(ifd, endian);
  for (var i = 0; i < count; i++) {
    final entry = ifd + 2 + i * 12;
    if (entry + 12 > tiff.length) return;
    if (data.getUint16(entry, endian) == 0x0112) {
      data.setUint16(entry + 8, 1, endian);
      return;
    }
  }
}

/// [jpeg] after its SOI, minus any APP1 segment that holds EXIF.
Uint8List _withoutExifSegments(Uint8List jpeg) {
  final out = BytesBuilder(copy: false);
  var at = 2;
  // Walk the marker segments up to the scan; everything from SOS on is
  // entropy-coded data and goes through untouched.
  while (at + 4 <= jpeg.length && jpeg[at] == 0xff) {
    final marker = jpeg[at + 1];
    if (marker == 0xda) break;
    final length = (jpeg[at + 2] << 8) | jpeg[at + 3];
    final end = at + 2 + length;
    if (end > jpeg.length) break;
    final isExif =
        marker == 0xe1 &&
        length >= 8 &&
        ascii.decode(jpeg.sublist(at + 4, at + 8), allowInvalid: true) ==
            'Exif';
    if (!isExif) out.add(Uint8List.sublistView(jpeg, at, end));
    at = end;
  }
  out.add(Uint8List.sublistView(jpeg, at));
  return out.takeBytes();
}

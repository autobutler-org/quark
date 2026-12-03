import 'package:quark/models/save_to_phone.dart';
import 'package:quark/services/phone_gallery_stub.dart'
    if (dart.library.io) 'package:quark/services/phone_gallery_io.dart'
    as platform;

/// The phone's photo library as Save to phone writes to it (#4167): Apple
/// Photos on iOS, the gallery on Android. Everywhere else there is no
/// library, access is denied, and nothing is ever saved.
abstract final class PhoneGallery {
  /// Asks for permission to add to the library: add-only on iOS when full
  /// access was not granted, pictures and videos on Android. Answers whether
  /// the app may add.
  static Future<bool> requestAddAccess() => platform.requestGalleryAddAccess();

  /// What the library already holds, for skipping a photo the phone has.
  /// Empty when the app may only add, not read.
  static Future<PhoneGalleryIndex> index() => platform.openGalleryIndex();

  /// Streams the Quark file [path] on [serial] onto a temporary file named
  /// [name], never whole into memory.
  static Future<PhoneGalleryFile> download(
    String serial,
    String path,
    String name,
  ) => platform.downloadForGallery(serial, path, name);

  /// Streams the file at [path] through SHA-256 on another isolate and
  /// answers lowercase hex.
  static Future<String> sha256Of(String path) => platform.sha256OfFile(path);

  /// Adds [save] to the library and answers the new asset's id. A Live
  /// Photo goes in as one Live Photo on iOS, and as its still and its video
  /// on Android, which has no Live Photos.
  static Future<String> save(PhoneGallerySave save) =>
      platform.saveToGallery(save);
}

/// What the phone's photo library already holds, as far as the app may read
/// it.
abstract class PhoneGalleryIndex {
  /// Whether the app may read the library. When it may not, [hasAsset] and
  /// [holds] know nothing.
  bool get canRead;

  /// Whether the library still holds the asset [id].
  bool hasAsset(String id);

  /// Whether the library holds a file of [size] bytes taken at [takenAt].
  Future<bool> holds({required DateTime takenAt, required int size});
}

/// The index of a library the app may not read: it holds nothing.
class EmptyPhoneGalleryIndex implements PhoneGalleryIndex {
  /// Creates the index.
  const EmptyPhoneGalleryIndex();

  @override
  bool get canRead => false;

  @override
  bool hasAsset(String id) => false;

  @override
  Future<bool> holds({required DateTime takenAt, required int size}) async =>
      false;
}

/// An index over the library's assets by capture date, which asks an
/// asset's size only when its date matches.
///
/// The Quark reads a photo's date from its EXIF and keeps it in UTC, and an
/// EXIF date with no offset is read as UTC already, so the same photo can be
/// a whole time zone apart on the two sides. A date matches at any whole
/// quarter hour up to [maxZoneOffset] either way; the size then decides.
class DatedPhoneGalleryIndex implements PhoneGalleryIndex {
  /// Creates the index over [created], each asset's id and creation date,
  /// asking [sizeOf] for an asset's size in bytes.
  DatedPhoneGalleryIndex({
    required Iterable<({String id, DateTime created})> created,
    required Future<int?> Function(String id) sizeOf,
  }) : _sizeOf = sizeOf {
    for (final asset in created) {
      _ids.add(asset.id);
      (_bySecond[_second(asset.created)] ??= []).add(asset.id);
    }
  }

  /// The furthest apart the same moment can be in two time zones.
  static const Duration maxZoneOffset = Duration(hours: 14);

  /// The step time zones move in.
  static const Duration zoneStep = Duration(minutes: 15);

  final Future<int?> Function(String id) _sizeOf;
  final Set<String> _ids = {};
  final Map<int, List<String>> _bySecond = {};
  final Map<String, int?> _sizes = {};

  static int _second(DateTime at) => at.millisecondsSinceEpoch ~/ 1000;

  @override
  bool get canRead => true;

  @override
  bool hasAsset(String id) => _ids.contains(id);

  @override
  Future<bool> holds({required DateTime takenAt, required int size}) async {
    final second = _second(takenAt);
    final steps = maxZoneOffset.inSeconds ~/ zoneStep.inSeconds;
    for (var step = -steps; step <= steps; step++) {
      for (final id
          in _bySecond[second + step * zoneStep.inSeconds] ??
              const <String>[]) {
        if (!_sizes.containsKey(id)) _sizes[id] = await _sizeOf(id);
        if (_sizes[id] == size) return true;
      }
    }
    return false;
  }
}

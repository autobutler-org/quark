import 'package:flutter/foundation.dart';
import 'package:quark/utils/file_kind.dart';

/// What a photo loses on its way off the Quark (#4177): its [location], the
/// GPS tags, and its [camera] details, the make, model, lens and serial
/// numbers. The account's choice is `AppSettings.downloadStrip`; one download
/// can flip [location] with [withLocation] and leave the setting alone.
///
/// The Quark does the removing (`GET /files/download?stripLocation=&
/// stripCamera=`), and only for the types [canRemoveLocation] names.
@immutable
class DownloadStrip {
  /// Creates the choice.
  const DownloadStrip({required this.location, required this.camera});

  /// What an account that never chose gets: location removed, camera
  /// details kept, the Quark's own defaults.
  static const DownloadStrip defaults = DownloadStrip(
    location: true,
    camera: false,
  );

  /// Whether the GPS tags are removed.
  final bool location;

  /// Whether the make, model, lens and serial numbers are removed.
  final bool camera;

  /// This choice with [location] in place of its own, for the one download a
  /// menu flips (#4496).
  DownloadStrip withLocation(bool location) =>
      DownloadStrip(location: location, camera: camera);

  /// The download's query parameters. Both are always sent: a request that
  /// leaves them out gets the stored bytes, or on the web the account's
  /// setting rather than this choice.
  Map<String, String> get query => {
    'stripLocation': '$location',
    'stripCamera': '$camera',
  };

  /// Whether a download of [name] under this choice goes out with its
  /// location still in it: removal was asked for, [name] is a photo or video,
  /// and the Quark cannot remove it from that type ([canRemoveLocation]).
  bool keepsLocationOf(String name) =>
      location && carriesLocation(name) && !canRemoveLocation(name);

  @override
  bool operator ==(Object other) =>
      other is DownloadStrip &&
      other.location == location &&
      other.camera == camera;

  @override
  int get hashCode => Object.hash(location, camera);

  @override
  String toString() => 'DownloadStrip(location: $location, camera: $camera)';
}

/// The extensions the Quark removes metadata from, in place
/// (`photoutil.StripMetadata`): JPEG, PNG and WebP. Every other photo or
/// video (HEIC, TIFF, RAW, video) goes out as stored. The web reads this to
/// tell the user, because the browser saves the file and the app never sees
/// the `X-Quark-Metadata-Removed` header the native apps read.
const Set<String> locationRemovableExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
};

/// Whether the Quark can remove the location from the file [name], see
/// [locationRemovableExtensions].
bool canRemoveLocation(String name) =>
    locationRemovableExtensions.contains(fileExtension(name));

/// Whether [name] is a kind of file that carries a location: a photo, a
/// camera RAW or a video, as `fileutil.CarriesLocation` decides on the Quark
/// (which also counts an SVG, whose "not removed" this leaves unsaid).
bool carriesLocation(String name) {
  final kind = fileKindForName(name);
  return kind == FileKind.image || kind == FileKind.video;
}

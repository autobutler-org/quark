import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// A kind of media the photo library has a ready-made view for (#4178),
/// worked out from file names, types and headers, never from the picture.
/// Listed in the order a `PhotoMediaTypeList` shows them.
enum PhotoMediaType {
  /// Videos, other than a Live Photo's companion clip.
  videos('videos', 'Videos', QuarkIcons.videocam_outlined),

  /// Photos that play: Live Photos and motion photos.
  live('live', 'Live Photos', QuarkIcons.motion_photos_on_outlined),

  /// Screenshots, by file name, folder or headers.
  screenshots('screenshots', 'Screenshots', QuarkIcons.screenshot_outlined),

  /// Camera RAW files.
  raw('raw', 'RAW', QuarkIcons.raw_on),

  /// Panoramas and 360 photos.
  panoramas('panoramas', 'Panoramas', QuarkIcons.panorama),

  /// Photos a phone's front camera took.
  selfies('selfies', 'Selfies', QuarkIcons.face_outlined),

  /// Videos recorded at 120 frames per second or more.
  slowMotion('slow-motion', 'Slow motion', QuarkIcons.slow_motion_video);

  const PhotoMediaType(this.id, this.label, this.icon);

  /// The kind's name on the Quark's API (`kind=<id>`), and the stable id its
  /// row's key is built from: `photo_media_type_<id>`.
  final String id;

  /// The row's name, and the view's title.
  final String label;

  /// The row's glyph.
  final IconData icon;

  /// The kind whose [id] is [id], or null for an id this client does not
  /// know.
  static PhotoMediaType? byId(String id) {
    for (final type in values) {
      if (type.id == id) return type;
    }
    return null;
  }
}

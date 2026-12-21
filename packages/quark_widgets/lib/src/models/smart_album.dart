import 'package:quark_icons/quark_icons.dart';
import 'package:material_ui/material_ui.dart';

/// A view of the photo library that sits among the system albums but is not
/// an album: nothing is added to it, it cannot be renamed or deleted, and its
/// photos are picked by a rule rather than by the user (#4180).
enum SmartAlbum {
  /// Every photo in the household's shared library, whoever added it (#4181).
  sharedLibrary('shared_library', 'Shared library', QuarkIcons.group_outlined),

  /// Photos added to the library in the last 30 days, newest first.
  recentlyAdded(
    'recently_added',
    'Recently added',
    QuarkIcons.schedule_rounded,
  ),

  /// The photos in the trash, each to restore or delete for good.
  recentlyDeleted(
    'recently_deleted',
    'Recently deleted',
    QuarkIcons.delete_outline,
  );

  const SmartAlbum(this.id, this.label, this.icon);

  /// The stable id its sidebar row's key is built from:
  /// `album_sidebar_<id>`.
  final String id;

  /// The row's name, and the view's title.
  final String label;

  /// The row's glyph.
  final IconData icon;
}

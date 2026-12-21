import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// The small two-people mark on a photo that is in the household's shared
/// library (#4181), so a person can tell at a glance what everyone sees.
///
/// Its colors are fixed rather than themed, as `LiveBadge`'s are: it is drawn
/// on top of a photograph, not on a surface. A screen reader hears [label].
///
/// Emits no `ValueKey`s; the thumbnail it sits on carries the tap target.
///
/// ```dart
/// if (photo.inSharedLibrary)
///   const Positioned(bottom: 4, right: 4, child: SharedLibraryBadge()),
/// ```
class SharedLibraryBadge extends StatelessWidget {
  /// Creates the badge.
  const SharedLibraryBadge({super.key});

  /// What a screen reader says for the badge, and for a tile wearing it.
  static const String label = 'In the shared library';

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
    decoration: BoxDecoration(
      color: Colors.black54,
      borderRadius: BorderRadius.circular(3),
    ),
    child: const Icon(
      QuarkIcons.group_outlined,
      size: 14,
      color: Colors.white,
      semanticLabel: label,
    ),
  );
}

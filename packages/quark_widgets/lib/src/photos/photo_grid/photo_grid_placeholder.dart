import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The square a `PhotoGrid` draws for a photo it knows is there but whose
/// page has not loaded (#4494): a plain card in the tiles' place, with
/// nothing to tap, so the grid keeps its shape while the library arrives.
///
/// A screen reader skips it; there is nothing in it to name yet.
///
/// Key: `photo_grid_placeholder_<id>`, set by the grid.
///
/// ```dart
/// const PhotoGridPlaceholder();
/// ```
class PhotoGridPlaceholder extends StatelessWidget {
  /// Creates a placeholder tile.
  const PhotoGridPlaceholder({super.key});

  @override
  Widget build(BuildContext context) =>
      ExcludeSemantics(child: ColoredBox(color: QuarkTokens.of(context).card));
}

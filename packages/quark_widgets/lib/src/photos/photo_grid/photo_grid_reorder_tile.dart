import 'package:material_ui/material_ui.dart';

import '../../models/photo_carry.dart';
import '../../theme/quark_tokens.dart';

/// Lets the photos of a `PhotoGrid` be dropped on one of its tiles, for an
/// album's custom order (#4194). `PhotoCarrySource` is what picks them up.
///
/// The tile a photo hovers is outlined. Dropping it calls [onReorder] with
/// the dragged tile's index and this one's.
class PhotoGridReorderTile extends StatelessWidget {
  /// Wraps [child], the tile at [index].
  const PhotoGridReorderTile({
    required this.index,
    required this.onReorder,
    required this.child,
    super.key,
  });

  /// The tile's index into the grid's photos.
  final int index;

  /// Called with the dragged tile's index and this tile's when one is
  /// dropped here.
  final void Function(int from, int to) onReorder;

  /// The tile.
  final Widget child;

  @override
  Widget build(BuildContext context) => DragTarget<PhotoCarry>(
    onWillAcceptWithDetails: (details) => details.data.index != index,
    onAcceptWithDetails: (details) => onReorder(details.data.index, index),
    builder: (context, candidates, _) => DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: candidates.isEmpty
            ? null
            : Border.all(color: QuarkTokens.of(context).primary, width: 3),
      ),
      child: child,
    ),
  );
}

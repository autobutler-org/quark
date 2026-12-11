import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Makes one tile of a `PhotoGrid` draggable onto the others, for an album's
/// custom order (#4194).
///
/// On a desktop a tile drags straight away, the way a file is dragged. On a
/// phone or tablet a finger first holds the tile for [touchDelay], shorter
/// than a long press, so the hold picks the photo up rather than opening its
/// menu, and a swipe that does not wait still scrolls. While a tile is dragged it
/// fades where it was, and the tile it hovers is outlined. Dropping it calls
/// [onReorder] with the dragged tile's index and this one's.
class PhotoGridReorderTile extends StatelessWidget {
  /// Wraps [child], the tile at [index].
  const PhotoGridReorderTile({
    required this.index,
    required this.feedback,
    required this.onReorder,
    required this.child,
    super.key,
  });

  /// How long a finger holds a tile before it is picked up: under
  /// [kLongPressTimeout], so the drag wins over the tile's long press.
  static const Duration touchDelay = Duration(milliseconds: 300);

  /// The tile's index into the grid's photos.
  final int index;

  /// What follows the pointer while the tile is dragged: usually its
  /// thumbnail.
  final Widget feedback;

  /// Called with the dragged tile's index and this tile's when one is
  /// dropped here.
  final void Function(int from, int to) onReorder;

  /// The tile.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final dragged = SizedBox.fromSize(
          size: constraints.biggest,
          child: Opacity(
            opacity: 0.85,
            child: Material(
              elevation: 6,
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              clipBehavior: Clip.antiAlias,
              child: feedback,
            ),
          ),
        );
        final faded = Opacity(opacity: 0.3, child: child);
        return DragTarget<int>(
          onWillAcceptWithDetails: (details) => details.data != index,
          onAcceptWithDetails: (details) => onReorder(details.data, index),
          builder: (context, candidates, _) {
            final target = DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: candidates.isEmpty
                    ? null
                    : Border.all(color: tokens.primary, width: 3),
              ),
              child: child,
            );
            return switch (defaultTargetPlatform) {
              TargetPlatform.android ||
              TargetPlatform.iOS ||
              TargetPlatform.fuchsia => LongPressDraggable<int>(
                data: index,
                delay: touchDelay,
                feedback: dragged,
                childWhenDragging: faded,
                child: target,
              ),
              _ => Draggable<int>(
                data: index,
                feedback: dragged,
                childWhenDragging: faded,
                child: target,
              ),
            };
          },
        );
      },
    );
  }
}

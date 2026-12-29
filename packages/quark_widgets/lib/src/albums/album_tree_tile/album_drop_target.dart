import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/photo_carry.dart';
import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';

/// Takes photos carried out of a `PhotoGrid` for one album row (#5876).
///
/// While photos are carried, a row that can take them is tinted and one that
/// cannot fades, so nobody tries a drop that does nothing. Pausing over a
/// folded row for [openDelay] opens it.
class AlbumDropTarget extends StatefulWidget {
  /// Wraps [child], the row of an album.
  const AlbumDropTarget({
    required this.isCarrying,
    required this.canTake,
    required this.onDropped,
    required this.child,
    this.onOpen,
    super.key,
  });

  /// How long photos wait over a folded row before it opens.
  static const Duration openDelay = Duration(milliseconds: 600);

  /// How far a row that cannot take the photos fades.
  static const double fadedOpacity = 0.35;

  /// Whether photos are being carried right now.
  final bool isCarrying;

  /// Whether the album takes them.
  final bool canTake;

  /// Called with the photos let go over the row.
  final ValueChanged<PhotoCarry> onDropped;

  /// Opens the row onto the albums inside it. Null for a row with none, or
  /// one already open.
  final VoidCallback? onOpen;

  /// The row.
  final Widget child;

  @override
  State<AlbumDropTarget> createState() => _AlbumDropTargetState();
}

class _AlbumDropTargetState extends State<AlbumDropTarget> {
  Timer? _open;

  bool _over(DragTargetDetails<PhotoCarry> details) {
    _open?.cancel();
    if (widget.onOpen != null) {
      _open = Timer(AlbumDropTarget.openDelay, () => widget.onOpen?.call());
    }
    return widget.canTake;
  }

  void _dropped(DragTargetDetails<PhotoCarry> details) {
    _open?.cancel();
    final box = context.findRenderObject()! as RenderBox;
    details.data.onLanded?.call(
      details.offset,
      box.localToGlobal(Offset.zero) & box.size,
    );
    widget.onDropped(details.data);
  }

  @override
  void dispose() {
    _open?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final duration = reduceMotionOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 150);
    final takes = widget.isCarrying && widget.canTake;
    return DragTarget<PhotoCarry>(
      onWillAcceptWithDetails: _over,
      onLeave: (_) => _open?.cancel(),
      onAcceptWithDetails: _dropped,
      builder: (context, candidates, _) => AnimatedOpacity(
        duration: duration,
        opacity: widget.isCarrying && !widget.canTake
            ? AlbumDropTarget.fadedOpacity
            : 1,
        child: AnimatedContainer(
          duration: duration,
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            color: tokens.primary.withValues(
              alpha: candidates.isNotEmpty
                  ? 0.18
                  : takes
                  ? 0.06
                  : 0,
            ),
            border: Border.all(
              width: 2,
              color: tokens.primary.withValues(
                alpha: candidates.isEmpty ? 0 : 1,
              ),
            ),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

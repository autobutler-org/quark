import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/photo_carry.dart';
import 'photo_carry_draggable.dart';
import 'photo_carry_flight.dart';
import 'photo_carry_stack.dart';

/// Lets one tile of a `PhotoGrid` be picked up and carried, alone or with the
/// selection it is part of (#5876).
///
/// A mouse lifts it straight away. With [touch], for an album's own order
/// (#4194), a finger lifts it too: on a phone or tablet it holds the tile for
/// [touchDelay] first, shorter than a long press, so the hold picks the photo
/// up rather than opening its menu, and a swipe that does not wait scrolls.
///
/// While it is carried the tile fades where it was. Escape calls the drag
/// off, and photos let go over nothing float back to their tile.
class PhotoCarrySource extends StatefulWidget {
  /// Wraps [child], the tile at [index].
  const PhotoCarrySource({
    required this.index,
    required this.ids,
    required this.feedback,
    required this.canLift,
    required this.child,
    this.touch = false,
    this.onStart,
    this.onEnd,
    super.key,
  });

  /// How long a finger holds a tile before it is picked up: under
  /// [kLongPressTimeout], so the drag wins over the tile's long press.
  static const Duration touchDelay = Duration(milliseconds: 300);

  /// The tile's index into the grid's photos.
  final int index;

  /// The photos that come along: this one, or the selection it is part of.
  final List<String> ids;

  /// What follows the pointer: usually the tile's thumbnail.
  final Widget feedback;

  /// Whether the pointer that went down on the tile may lift it.
  final bool Function(PointerDownEvent event) canLift;

  /// Whether a finger can lift the tile too.
  final bool touch;

  /// Called with the carried photos as they lift.
  final ValueChanged<List<String>>? onStart;

  /// Called when the drag is over, dropped or not.
  final VoidCallback? onEnd;

  /// The tile.
  final Widget child;

  @override
  State<PhotoCarrySource> createState() => _PhotoCarrySourceState();
}

class _PhotoCarrySourceState extends State<PhotoCarrySource> {
  Drag? _drag;
  Size _tile = Size.zero;
  // What was picked up, which a rebuild during the drag must not change.
  late List<String> _ids;
  late Widget _picture;

  Size get _size => PhotoCarryStack.sizeFor(_tile);

  bool _canLift(PointerDownEvent event) => widget.canLift(event);

  void _started(Drag drag) {
    _drag = drag;
    _ids = widget.ids;
    _picture = PhotoCarryStack(
      size: _size,
      count: _ids.length,
      child: widget.feedback,
    );
    FocusManager.instance.addEarlyKeyEventHandler(_key);
    setState(() {});
    widget.onStart?.call(_ids);
  }

  KeyEventResult _key(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) _drag?.cancel();
    return KeyEventResult.handled;
  }

  void _ended(DraggableDetails details) {
    if (!details.wasAccepted) {
      final box = context.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        _fly(
          details.offset,
          box.localToGlobal(Offset.zero) & box.size,
          fades: false,
        );
      }
    }
    _over();
    setState(() {});
    widget.onEnd?.call();
  }

  void _over() {
    _drag = null;
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
  }

  void _fly(Offset from, Rect to, {required bool fades}) {
    if (!mounted) return;
    PhotoCarryFlight.show(
      context,
      from: from & _size,
      to: to,
      fades: fades,
      child: _picture,
    );
  }

  /// Where the pointer holds the picture: the same spot of it as of the tile.
  Offset _anchor(
    Draggable<Object> draggable,
    BuildContext context,
    Offset position,
  ) {
    final box = context.findRenderObject()! as RenderBox;
    final scale = _size.width / box.size.width;
    return box.globalToLocal(position) * scale;
  }

  @override
  void dispose() {
    // The tile went away under the drag, so nobody is left to report to once
    // the pointer lifts.
    if (_drag case final drag?) {
      _over();
      final onEnd = widget.onEnd;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        drag.cancel();
        onEnd?.call();
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _tile = constraints.biggest;
      final data = PhotoCarry(
        ids: widget.ids,
        index: widget.index,
        onLanded: (from, into) => _fly(from, into, fades: true),
      );
      final feedback = PhotoCarryStack(
        size: _size,
        count: widget.ids.length,
        child: widget.feedback,
      );
      final child = Opacity(
        opacity: _drag == null ? 1 : 0.3,
        child: widget.child,
      );
      final holds =
          widget.touch &&
          switch (defaultTargetPlatform) {
            TargetPlatform.android ||
            TargetPlatform.iOS ||
            TargetPlatform.fuchsia => true,
            _ => false,
          };
      if (holds) {
        return PhotoCarryHoldDraggable(
          delay: PhotoCarrySource.touchDelay,
          onDrag: _started,
          data: data,
          feedback: feedback,
          dragAnchorStrategy: _anchor,
          onDragEnd: _ended,
          child: child,
        );
      }
      return PhotoCarryDraggable(
        canLift: _canLift,
        onDrag: _started,
        anyDevice: widget.touch,
        data: data,
        feedback: feedback,
        dragAnchorStrategy: _anchor,
        onDragEnd: _ended,
        child: child,
      );
    },
  );
}

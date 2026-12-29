import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Reports every pointer that goes down on a sliver, the gaps between its
/// children included, so a drag that starts beside the photos of a
/// `PhotoGrid` can select them (#5876).
///
/// It only listens. It takes part in no gesture arena.
class PhotoGridEmptySpace extends SingleChildRenderObjectWidget {
  /// Wraps [sliver].
  const PhotoGridEmptySpace({
    required this.onPointerDown,
    required Widget sliver,
    super.key,
  }) : super(child: sliver);

  /// Called with each pointer that goes down, after whatever it hit inside
  /// the sliver has seen it.
  final ValueChanged<PointerDownEvent> onPointerDown;

  @override
  RenderPhotoGridEmptySpace createRenderObject(BuildContext context) =>
      RenderPhotoGridEmptySpace(onPointerDown);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderPhotoGridEmptySpace renderObject,
  ) => renderObject.onPointerDown = onPointerDown;
}

/// The render object of a [PhotoGridEmptySpace].
class RenderPhotoGridEmptySpace extends RenderProxySliver {
  /// Creates one reporting to [onPointerDown].
  RenderPhotoGridEmptySpace(this.onPointerDown);

  /// See [PhotoGridEmptySpace.onPointerDown].
  ValueChanged<PointerDownEvent> onPointerDown;

  @override
  bool hitTestSelf({
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) => true;

  @override
  void handleEvent(PointerEvent event, SliverHitTestEntry entry) {
    if (event is PointerDownEvent) onPointerDown(event);
  }
}

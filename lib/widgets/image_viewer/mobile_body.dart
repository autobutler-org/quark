import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/widgets/image_viewer/metadata_drawer.dart';
import 'package:quark_widgets/quark_widgets.dart' show reduceMotionOf;

/// The photo viewer at phone widths: the photo, full screen, with the
/// metadata drawer dragged up over it only while [sidebarOpen].
///
/// The page keeps [sidebarOpen] false until the Info action asks for the
/// details, so the photo opens with nothing over it (#4235). The drawer then
/// peeks at the date and place and opens, by its handle or its rows, far
/// enough to reach every section (#3359).
class MobileBody extends StatelessWidget {
  static const _minSize = 0.08;
  static const _peekSize = 0.28;
  static const _maxSize = 0.85;
  static const _snapSizes = [_minSize, _peekSize, _maxSize];

  /// How fast a handle drag has to end, in logical pixels per second, to
  /// carry the sheet on to the next snap rather than the nearest.
  static const _flingVelocity = 300.0;

  final Widget photoArea;
  final bool sidebarOpen;
  final DraggableScrollableController drawerController;
  final String name;

  /// The file's size in bytes when known, for a photo without metadata.
  final int? fileSize;

  final PhotoMetadata? metadata;
  final bool loading;
  final void Function(AlbumRef album) onAlbumTap;

  /// The photo's Caption section (#4176), placed first; null for a photo
  /// with no Quark path, or one with no caption the viewer may not edit.
  final Widget? caption;

  /// The photo's tags (#3567), placed after its albums; null for a photo
  /// with no Quark path, which cannot carry any.
  final Widget? tags;

  /// Opens the location editor (#4175); null for an account that cannot
  /// change the photo's location.
  final VoidCallback? onEditLocation;

  /// Opens the date editor (#4174); null leaves the Edit row out, for a
  /// photo the account can only read.
  final VoidCallback? onEditDate;

  const MobileBody({
    super.key,
    required this.photoArea,
    required this.sidebarOpen,
    required this.drawerController,
    required this.name,
    this.fileSize,
    required this.metadata,
    required this.loading,
    required this.onAlbumTap,
    this.caption,
    this.tags,
    this.onEditLocation,
    this.onEditDate,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        photoArea,
        if (sidebarOpen)
          DraggableScrollableSheet(
            controller: drawerController,
            initialChildSize: _peekSize,
            minChildSize: _minSize,
            maxChildSize: _maxSize,
            snap: true,
            snapSizes: _snapSizes,
            builder: (context, scrollController) => MetadataDrawer(
              scrollController: scrollController,
              name: name,
              fileSize: fileSize,
              metadata: metadata,
              loading: loading,
              onAlbumTap: onAlbumTap,
              caption: caption,
              tags: tags,
              onEditLocation: onEditLocation,
              onEditDate: onEditDate,
              onHandleDrag: _dragBy,
              onHandleDragEnd: (velocity) => _settle(context, velocity),
            ),
          ),
      ],
    );
  }

  void _dragBy(double dy) {
    if (!drawerController.isAttached) return;
    final size = drawerController.size - drawerController.pixelsToSize(dy);
    drawerController.jumpTo(size.clamp(_minSize, _maxSize));
  }

  /// Snaps the sheet after a handle drag: to the next snap in the fling's
  /// direction, or to the nearest one when the handle was let go at rest. Under
  /// reduced motion it jumps there.
  void _settle(BuildContext context, double velocity) {
    if (!drawerController.isAttached) return;
    final size = drawerController.size;
    final double target;
    if (velocity <= -_flingVelocity) {
      target = _snapSizes.firstWhere((s) => s > size, orElse: () => _maxSize);
    } else if (velocity >= _flingVelocity) {
      target = _snapSizes.lastWhere((s) => s < size, orElse: () => _minSize);
    } else {
      target = _snapSizes.reduce(
        (a, b) => (a - size).abs() <= (b - size).abs() ? a : b,
      );
    }
    if (reduceMotionOf(context)) {
      drawerController.jumpTo(target);
      return;
    }
    drawerController.animateTo(
      target,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }
}

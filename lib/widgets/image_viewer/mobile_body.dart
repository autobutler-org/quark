import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/metadata_drawer.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show QuarkDisplayFeatures, reduceMotionOf;

/// The photo viewer at phone widths: the photo, full screen, with the
/// metadata drawer dragged up over it only while [sidebarOpen].
///
/// The page keeps [sidebarOpen] false until the Info action asks for the
/// details, so the photo opens with nothing over it (#4235). The drawer then
/// peeks at the date and place and opens, by its handle or its rows, far
/// enough to reach every section (#3359). It slides in and out, and dragged
/// down past its peek it asks to close through [onDismissInfo] (#5723).
class MobileBody extends StatefulWidget {
  static const _minSize = 0.08;
  static const _peekSize = 0.28;
  static const _maxSize = 0.85;
  static const _snapSizes = [_minSize, _peekSize, _maxSize];

  /// How fast a handle drag has to end, in logical pixels per second, to
  /// carry the sheet on to the next snap rather than the nearest.
  static const _flingVelocity = 300.0;

  final Widget photoArea;

  /// Optional action bar rendered inside the lower tabletop sub-screen when a
  /// horizontal hinge splits the viewer.
  final Widget? bottomBar;

  final bool sidebarOpen;

  /// Called when the drawer is dragged down to its smallest and let go.
  final VoidCallback? onDismissInfo;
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
    this.bottomBar,
    required this.sidebarOpen,
    this.onDismissInfo,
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
  State<MobileBody> createState() => _MobileBodyState();
}

class _MobileBodyState extends State<MobileBody>
    with SingleTickerProviderStateMixin {
  /// How far in the drawer has slid.
  late final AnimationController _slide = AnimationController(
    vsync: this,
    duration: ImageViewerConfig.chromeFadeDuration,
    value: widget.sidebarOpen ? 1 : 0,
  )..addStatusListener(_onSlideStatus);

  /// Whether the drawer is built: while open, and until it has slid out.
  late bool _shown = widget.sidebarOpen;

  /// Fingers on the drawer. It never closes under one, which may yet drag it
  /// back up.
  int _touches = 0;

  @override
  void didUpdateWidget(MobileBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sidebarOpen == widget.sidebarOpen) return;
    if (widget.sidebarOpen) _shown = true;
    if (reduceMotionOf(context)) {
      _slide.value = widget.sidebarOpen ? 1 : 0;
      _shown = widget.sidebarOpen;
    } else {
      widget.sidebarOpen ? _slide.forward() : _slide.reverse();
    }
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  void _onSlideStatus(AnimationStatus status) {
    if (status.isDismissed && _shown && !widget.sidebarOpen) {
      setState(() => _shown = false);
    }
  }

  void _dismissAtSmallest() {
    final drawer = widget.drawerController;
    if (_touches > 0 || !widget.sidebarOpen || !drawer.isAttached) return;
    if (drawer.size <= MobileBody._minSize + 0.005) {
      widget.onDismissInfo?.call();
    }
  }

  void _onLift(PointerEvent _) {
    _touches = math.max(0, _touches - 1);
    _dismissAtSmallest();
  }

  @override
  Widget build(BuildContext context) {
    Widget buildSheet({bool expandedInTabletop = false}) => AnimatedBuilder(
      animation: _slide,
      // Down by the drawer's own height: the sheet's box is the whole
      // body, however little of it shows.
      builder: (_, child) => FractionalTranslation(
        translation: Offset(
          0,
          (1 - Curves.easeOutCubic.transform(_slide.value)) *
              (widget.drawerController.isAttached
                  ? widget.drawerController.size
                  : (expandedInTabletop ? 1.0 : MobileBody._peekSize)),
        ),
        child: child,
      ),
      child: Listener(
        onPointerDown: (_) => _touches++,
        onPointerUp: _onLift,
        onPointerCancel: _onLift,
        child: NotificationListener<DraggableScrollableNotification>(
          onNotification: (_) {
            _dismissAtSmallest();
            return false;
          },
          child: DraggableScrollableSheet(
            controller: widget.drawerController,
            initialChildSize: expandedInTabletop ? 1.0 : MobileBody._peekSize,
            minChildSize: MobileBody._minSize,
            maxChildSize: expandedInTabletop ? 1.0 : MobileBody._maxSize,
            snap: true,
            snapSizes: expandedInTabletop
                ? const [MobileBody._minSize, 1.0]
                : MobileBody._snapSizes,
            builder: (context, scrollController) => MetadataDrawer(
              scrollController: scrollController,
              name: widget.name,
              fileSize: widget.fileSize,
              metadata: widget.metadata,
              loading: widget.loading,
              onAlbumTap: widget.onAlbumTap,
              caption: widget.caption,
              tags: widget.tags,
              onEditLocation: widget.onEditLocation,
              onEditDate: widget.onEditDate,
              onHandleDrag: _dragBy,
              onHandleDragEnd: (velocity) => _settle(context, velocity),
            ),
          ),
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final tabletop = QuarkDisplayFeatures.of(context).tabletopSplitFor(
          bodyHeight: constraints.maxHeight,
          bottomInset: MediaQuery.viewInsetsOf(context).bottom,
        );
        if (tabletop != null &&
            tabletop.topHeight > 0 &&
            tabletop.bottomHeight > 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: tabletop.topHeight,
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  tabletop.topSubScreen,
                  child: widget.photoArea,
                ),
              ),
              SizedBox(height: tabletop.seamHeight),
              Expanded(
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  tabletop.bottomSubScreen,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ?widget.bottomBar,
                      Expanded(
                        child: Stack(
                          children: [
                            if (_shown) buildSheet(expandedInTabletop: true),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        }
        return Stack(children: [widget.photoArea, if (_shown) buildSheet()]);
      },
    );
  }

  void _dragBy(double dy) {
    if (!widget.drawerController.isAttached) return;
    final size =
        widget.drawerController.size - widget.drawerController.pixelsToSize(dy);
    widget.drawerController.jumpTo(
      size.clamp(MobileBody._minSize, MobileBody._maxSize),
    );
  }

  /// Snaps the sheet after a handle drag: to the next snap in the fling's
  /// direction, or to the nearest one when the handle was let go at rest. Under
  /// reduced motion it jumps there.
  void _settle(BuildContext context, double velocity) {
    if (!widget.drawerController.isAttached) return;
    final size = widget.drawerController.size;
    final double target;
    if (velocity <= -MobileBody._flingVelocity) {
      target = MobileBody._snapSizes.firstWhere(
        (s) => s > size,
        orElse: () => MobileBody._maxSize,
      );
    } else if (velocity >= MobileBody._flingVelocity) {
      target = MobileBody._snapSizes.lastWhere(
        (s) => s < size,
        orElse: () => MobileBody._minSize,
      );
    } else {
      target = MobileBody._snapSizes.reduce(
        (a, b) => (a - size).abs() <= (b - size).abs() ? a : b,
      );
    }
    if (reduceMotionOf(context)) {
      widget.drawerController.jumpTo(target);
      return;
    }
    widget.drawerController.animateTo(
      target,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }
}

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';
import 'comic_page_slot.dart';

/// Displays comic pages in a continuous vertical strip with pinch and
/// double-tap zoom, reporting the active page as the reader scrolls.
class ComicContinuousView extends StatefulWidget {
  /// Creates a continuous vertical strip view of [pageCount] pages.
  const ComicContinuousView({
    required this.pageCount,
    required this.initialPage,
    required this.maxImageBytes,
    required this.pageBuilder,
    required this.onPageVisible,
    this.pageSizeBytes,
    this.oversizedMessage,
    this.onCenterTap,
    this.footer,
    super.key,
  });

  /// Total number of comic pages.
  final int pageCount;

  /// Starting page index.
  final int initialPage;

  /// Byte limit enforced before invoking [pageBuilder].
  final int maxImageBytes;

  /// Page widget builder.
  final ComicPageBuilder pageBuilder;

  /// Optional page size lookup in bytes.
  final ComicPageSizeCallback? pageSizeBytes;

  /// Optional oversized-page copy.
  final String? oversizedMessage;

  /// Called when the top visible page changes.
  final ValueChanged<int> onPageVisible;

  /// Called when the strip is tapped to toggle chrome bars.
  final VoidCallback? onCenterTap;

  /// Optional footer shown after the last page.
  final Widget? footer;

  @override
  State<ComicContinuousView> createState() => _ComicContinuousViewState();
}

class _ComicContinuousViewState extends State<ComicContinuousView>
    with SingleTickerProviderStateMixin {
  static const double _doubleTapScale = 2.0;
  static const double _maxScale = 4.0;
  static const double _zoomThreshold = 1.01;
  static const Duration _zoomDuration = Duration(milliseconds: 180);

  final _scrollController = ScrollController();
  final _transform = TransformationController();
  late final AnimationController _zoomAnim = AnimationController(
    vsync: this,
    duration: _zoomDuration,
  );
  Animation<Matrix4>? _matrixAnim;
  final _itemKeys = <int, GlobalKey>{};
  int _visiblePage = 0;
  bool _isZoomed = false;
  Offset? _doubleTapDownPosition;

  @override
  void initState() {
    super.initState();
    _visiblePage = widget.initialPage.clamp(
      0,
      widget.pageCount > 0 ? widget.pageCount - 1 : 0,
    );
    _transform.addListener(_handleTransform);
    _zoomAnim.addListener(_tickAnimation);
    if (_visiblePage > 0) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        final box = context.findRenderObject();
        final viewportHeight = box is RenderBox && box.hasSize
            ? box.size.height
            : 600.0;
        final target = (_visiblePage * viewportHeight).clamp(
          0.0,
          _scrollController.position.maxScrollExtent,
        );
        _scrollController.jumpTo(target);
      });
    }
  }

  @override
  void dispose() {
    _zoomAnim.removeListener(_tickAnimation);
    _zoomAnim.dispose();
    _transform.removeListener(_handleTransform);
    _transform.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _tickAnimation() {
    final anim = _matrixAnim;
    if (anim != null) {
      _transform.value = anim.value;
    }
  }

  void _handleTransform() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > _zoomThreshold;
    if (zoomed != _isZoomed) {
      setState(() => _isZoomed = zoomed);
    }
  }

  void _handleDoubleTap() {
    _zoomAnim.stop();
    Matrix4 target;
    if (_isZoomed) {
      target = Matrix4.identity();
    } else {
      final focal = _doubleTapDownPosition ?? Offset.zero;
      final dx = -focal.dx * (_doubleTapScale - 1);
      final dy = -focal.dy * (_doubleTapScale - 1);
      target = Matrix4.identity()
        ..translateByDouble(dx, dy, 0, 1)
        ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1, 1);
    }
    if (reduceMotionOf(context)) {
      _matrixAnim = null;
      _transform.value = target;
      return;
    }
    _matrixAnim = Matrix4Tween(
      begin: _transform.value.clone(),
      end: target,
    ).animate(CurvedAnimation(parent: _zoomAnim, curve: Curves.easeOutCubic));
    _zoomAnim.forward(from: 0);
  }

  GlobalKey _keyFor(int index) =>
      _itemKeys.putIfAbsent(index, () => GlobalKey());

  void _updateVisiblePage() {
    final rootBox = context.findRenderObject();
    if (rootBox is! RenderBox || !rootBox.hasSize) return;
    final rootTop = rootBox.localToGlobal(Offset.zero).dy;
    final probeY = rootTop + rootBox.size.height * 0.25;
    int? bestPage;
    double bestDistance = double.infinity;
    for (final entry in _itemKeys.entries) {
      final box = entry.value.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      if (probeY >= top && probeY <= bottom) {
        bestPage = entry.key;
        break;
      }
      final dist = (top - probeY).abs();
      if (dist < bestDistance) {
        bestDistance = dist;
        bestPage = entry.key;
      }
    }
    if (bestPage != null && bestPage != _visiblePage) {
      _visiblePage = bestPage;
      widget.onPageVisible(bestPage);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final footer = widget.footer;
    final totalItems = widget.pageCount + (footer == null ? 0 : 1);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onDoubleTapDown: (details) =>
          _doubleTapDownPosition = details.localPosition,
      onDoubleTap: _handleDoubleTap,
      onTap: widget.onCenterTap,
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 1.0,
        maxScale: _maxScale,
        panEnabled: _isZoomed,
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification is ScrollUpdateNotification ||
                notification is ScrollEndNotification) {
              _updateVisiblePage();
            }
            return false;
          },
          child: ListView.builder(
            key: const ValueKey('comic_continuous_list'),
            controller: _scrollController,
            physics: _isZoomed
                ? const NeverScrollableScrollPhysics()
                : const AlwaysScrollableScrollPhysics(),
            itemCount: totalItems,
            itemBuilder: (context, index) {
              if (index == widget.pageCount && footer != null) {
                return footer;
              }
              return Padding(
                key: _keyFor(index),
                padding: EdgeInsets.only(
                  bottom: index < widget.pageCount - 1 ? tokens.spacingXs : 0,
                ),
                child: ComicPageSlot(
                  page: index,
                  sizeBytes: widget.pageSizeBytes?.call(index),
                  maxImageBytes: widget.maxImageBytes,
                  pageBuilder: widget.pageBuilder,
                  oversizedMessage: widget.oversizedMessage,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

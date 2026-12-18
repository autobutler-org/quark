import 'package:material_ui/material_ui.dart';

import '../../models/comic_layout.dart';
import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';
import 'comic_page_slot.dart';

/// Displays one paged comic spread (single page, fit-width vertical scroll, or
/// two-page side-by-side spread) with pinch and double-tap zoom, drag to pan,
/// and tap-zone page turning that ignores turn taps while zoomed in.
class ComicSpreadPage extends StatefulWidget {
  /// Creates a spread holding [pages] (one or two page indices).
  const ComicSpreadPage({
    required this.spreadIndex,
    required this.pages,
    required this.layoutMode,
    required this.rightToLeft,
    required this.maxImageBytes,
    required this.pageBuilder,
    required this.onNext,
    required this.onPrevious,
    this.pageSizeBytes,
    this.oversizedMessage,
    this.onCenterTap,
    this.onZoomChanged,
    super.key,
  });

  /// Zero-based spread index.
  final int spreadIndex;

  /// Page indices in reading order (length 1 or 2).
  final List<int> pages;

  /// Active comic layout mode (non-continuous).
  final ComicLayoutMode layoutMode;

  /// Whether reading direction is right to left (reverses tap zones and spread
  /// order).
  final bool rightToLeft;

  /// Byte limit enforced before invoking [pageBuilder].
  final int maxImageBytes;

  /// Page widget builder.
  final ComicPageBuilder pageBuilder;

  /// Optional page size lookup in bytes.
  final ComicPageSizeCallback? pageSizeBytes;

  /// Optional oversized-page copy.
  final String? oversizedMessage;

  /// Advances to the next spread.
  final VoidCallback onNext;

  /// Returns to the previous spread.
  final VoidCallback onPrevious;

  /// Called when the center third of the page is tapped.
  final VoidCallback? onCenterTap;

  /// Notifies the parent when zoom transitions between 1x and zoomed in.
  final ValueChanged<bool>? onZoomChanged;

  @override
  State<ComicSpreadPage> createState() => _ComicSpreadPageState();
}

class _ComicSpreadPageState extends State<ComicSpreadPage>
    with SingleTickerProviderStateMixin {
  static const double _doubleTapScale = 2.5;
  static const double _maxScale = 4.0;
  static const double _zoomThreshold = 1.01;
  static const Duration _zoomDuration = Duration(milliseconds: 180);

  final _transform = TransformationController();
  late final AnimationController _zoomAnim = AnimationController(
    vsync: this,
    duration: _zoomDuration,
  );
  Animation<Matrix4>? _matrixAnim;
  bool _isZoomed = false;
  Offset? _doubleTapDownPosition;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_handleTransform);
    _zoomAnim.addListener(_tickAnimation);
  }

  @override
  void didUpdateWidget(ComicSpreadPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.layoutMode != widget.layoutMode ||
        oldWidget.spreadIndex != widget.spreadIndex) {
      _resetZoomImmediate();
    }
  }

  @override
  void dispose() {
    _zoomAnim.removeListener(_tickAnimation);
    _zoomAnim.dispose();
    _transform.removeListener(_handleTransform);
    _transform.dispose();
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
      _isZoomed = zoomed;
      widget.onZoomChanged?.call(zoomed);
    }
  }

  void _resetZoomImmediate() {
    _zoomAnim.stop();
    _matrixAnim = null;
    if (_transform.value != Matrix4.identity()) {
      _transform.value = Matrix4.identity();
    }
  }

  void _animateToMatrix(Matrix4 target) {
    _zoomAnim.stop();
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

  void _handleDoubleTap() {
    if (_isZoomed) {
      _animateToMatrix(Matrix4.identity());
      return;
    }
    final focal = _doubleTapDownPosition ?? Offset.zero;
    final dx = -focal.dx * (_doubleTapScale - 1);
    final dy = -focal.dy * (_doubleTapScale - 1);
    final target = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1, 1);
    _animateToMatrix(target);
  }

  void _handleTapUp(TapUpDetails details, double width) {
    if (width <= 0) return;
    final third = width / 3;
    final x = details.localPosition.dx;
    if (x >= third && x <= third * 2) {
      widget.onCenterTap?.call();
      return;
    }
    // Turn taps are ignored while zoomed in so the reader can inspect and pan.
    if (_isZoomed) return;
    final tappedRight = x > third * 2;
    if (widget.rightToLeft) {
      if (tappedRight) {
        widget.onPrevious();
      } else {
        widget.onNext();
      }
    } else {
      if (tappedRight) {
        widget.onNext();
      } else {
        widget.onPrevious();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return LayoutBuilder(
      key: ValueKey('comic_spread_${widget.spreadIndex}'),
      builder: (context, constraints) {
        final Widget content;
        if (widget.layoutMode == ComicLayoutMode.fitWidth) {
          final page = widget.pages.first;
          content = SingleChildScrollView(
            key: ValueKey('comic_fit_width_scroll_$page'),
            child: SizedBox(
              width: constraints.maxWidth,
              child: ComicPageSlot(
                page: page,
                sizeBytes: widget.pageSizeBytes?.call(page),
                maxImageBytes: widget.maxImageBytes,
                pageBuilder: widget.pageBuilder,
                oversizedMessage: widget.oversizedMessage,
              ),
            ),
          );
        } else if (widget.pages.length == 2) {
          final ordered = widget.rightToLeft
              ? [widget.pages[1], widget.pages[0]]
              : [widget.pages[0], widget.pages[1]];
          content = SizedBox.expand(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Center(
                    child: ComicPageSlot(
                      page: ordered[0],
                      sizeBytes: widget.pageSizeBytes?.call(ordered[0]),
                      maxImageBytes: widget.maxImageBytes,
                      pageBuilder: widget.pageBuilder,
                      oversizedMessage: widget.oversizedMessage,
                    ),
                  ),
                ),
                SizedBox(width: tokens.spacingXs),
                Expanded(
                  child: Center(
                    child: ComicPageSlot(
                      page: ordered[1],
                      sizeBytes: widget.pageSizeBytes?.call(ordered[1]),
                      maxImageBytes: widget.maxImageBytes,
                      pageBuilder: widget.pageBuilder,
                      oversizedMessage: widget.oversizedMessage,
                    ),
                  ),
                ),
              ],
            ),
          );
        } else {
          final page = widget.pages.first;
          content = SizedBox.expand(
            child: Center(
              child: ComicPageSlot(
                page: page,
                sizeBytes: widget.pageSizeBytes?.call(page),
                maxImageBytes: widget.maxImageBytes,
                pageBuilder: widget.pageBuilder,
                oversizedMessage: widget.oversizedMessage,
              ),
            ),
          );
        }
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTapDown: (details) =>
              _doubleTapDownPosition = details.localPosition,
          onDoubleTap: _handleDoubleTap,
          onTapUp: (details) => _handleTapUp(details, constraints.maxWidth),
          child: InteractiveViewer(
            transformationController: _transform,
            minScale: 1.0,
            maxScale: _maxScale,
            panEnabled: _isZoomed,
            child: content,
          ),
        );
      },
    );
  }
}

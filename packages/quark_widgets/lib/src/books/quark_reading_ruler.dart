import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/reading_ruler.dart';
import '../theme/quark_reader_palette.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'quark_reading_ruler/reading_ruler_arrows.dart';
import 'quark_reading_ruler/reading_ruler_geometry.dart';
import 'quark_reading_ruler/reading_ruler_painter.dart';

/// A reading ruler laid over a book view (#4913): a band snapped to the
/// text's real rendered line positions so a reader can track one, two, or
/// three lines at a time.
///
/// The ruler renders either a translucent tinted band over the active lines
/// ([ReadingRulerStyle.tinted]) or a dimming veil over everything outside the
/// band ([ReadingRulerStyle.dimmed]), with colors derived from [palette] (or
/// the theme's [QuarkTokens] when [palette] is null) so text stays readable on
/// every page color.
///
/// It holds no reading position of its own: [activeLine] is the caller's line
/// index in [lines], and dragging the band vertically or tapping the up and
/// down arrow buttons at its edge reports the new snapped index through
/// [onLineChanged]. Stepping past the bottom when [canAdvanceBeyondEnd] is
/// true calls [onReachedEnd] so paged views can turn the page; stepping above
/// the top when [canRetreatBeforeStart] is true calls [onReachedStart].
///
/// Moving the band animates softly over [moveDuration]; under reduced motion
/// (`MediaQuery.disableAnimationsOf` or platform `reduceMotion`), movement is
/// instant.
///
/// Keys: `reading_ruler_overlay` on the painted layer, `reading_ruler_band` on
/// the draggable band rectangle, `reading_ruler_up` and `reading_ruler_down` on
/// the edge step buttons.
///
/// ```dart
/// QuarkReadingRuler(
///   lines: renderedLines,
///   activeLine: lineIndex,
///   settings: const ReadingRulerSettings(enabled: true, lines: 2),
///   palette: readerPalette,
///   onLineChanged: (index) => setState(() => lineIndex = index),
/// );
/// ```
class QuarkReadingRuler extends StatefulWidget {
  /// Creates a reading ruler over [lines] positioned at [activeLine].
  const QuarkReadingRuler({
    required this.lines,
    required this.activeLine,
    required this.settings,
    required this.onLineChanged,
    this.palette,
    this.onReachedEnd,
    this.onReachedStart,
    this.canAdvanceBeyondEnd = false,
    this.canRetreatBeforeStart = false,
    super.key,
  });

  /// Duration of the band's vertical glide between lines when reduced motion
  /// is off.
  static const Duration moveDuration = Duration(milliseconds: 140);

  /// The rendered text line positions in viewport coordinates, in reading
  /// order.
  final List<ReadingRulerLine> lines;

  /// The zero-based index in [lines] of the first line inside the band.
  final int activeLine;

  /// Style, line height, color, and strength of the ruler.
  final ReadingRulerSettings settings;

  /// Called with the new line index when the band is stepped or dragged.
  final ValueChanged<int> onLineChanged;

  /// The reader palette used to derive band, border, and dim colors; null
  /// falls back to the current [QuarkTokens].
  final QuarkReaderPalette? palette;

  /// Called when the down button is tapped at the last line while
  /// [canAdvanceBeyondEnd] is true.
  final VoidCallback? onReachedEnd;

  /// Called when the up button is tapped at the first line while
  /// [canRetreatBeforeStart] is true.
  final VoidCallback? onReachedStart;

  /// Whether stepping down at the bottom line can advance further (for
  /// example, turning to the next page in paged mode).
  final bool canAdvanceBeyondEnd;

  /// Whether stepping up at the first line can move earlier (for example,
  /// turning to the previous page in paged mode).
  final bool canRetreatBeforeStart;

  @override
  State<QuarkReadingRuler> createState() => _QuarkReadingRulerState();
}

class _QuarkReadingRulerState extends State<QuarkReadingRuler>
    with WidgetsBindingObserver {
  double? _dragStartTop;
  double? _dragDelta;
  double? _dragViewportX;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) setState(() {});
  }

  void _stepUp() {
    final prev = previousRulerIndex(
      widget.lines,
      widget.activeLine,
      widget.settings.lines,
    );
    if (prev != null) {
      widget.onLineChanged(prev);
    } else if (widget.canRetreatBeforeStart) {
      widget.onReachedStart?.call();
    }
  }

  void _stepDown() {
    final next = nextRulerIndex(
      widget.lines,
      widget.activeLine,
      widget.settings.lines,
    );
    if (next != null) {
      widget.onLineChanged(next);
    } else if (widget.canAdvanceBeyondEnd) {
      widget.onReachedEnd?.call();
    }
  }

  void _onDragStart(Rect band, DragStartDetails details) {
    setState(() {
      _dragStartTop = band.top;
      _dragDelta = 0;
      _dragViewportX = band.left + details.localPosition.dx;
    });
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_dragStartTop == null) return;
    setState(() {
      _dragDelta = (_dragDelta ?? 0) + details.delta.dy;
      _dragViewportX = (_dragViewportX ?? 0) + details.delta.dx;
    });
  }

  void _onDragEnd(Rect targetBand, Size viewport) {
    final startTop = _dragStartTop;
    final delta = _dragDelta;
    final viewportX = _dragViewportX;
    setState(() {
      _dragStartTop = null;
      _dragDelta = null;
      _dragViewportX = null;
    });
    if (startTop == null || delta == null) return;
    final maxTop = math.max(0.0, viewport.height - targetBand.height);
    final droppedTop = (startTop + delta).clamp(0.0, maxTop);
    final nearest = nearestRulerIndex(
      lines: widget.lines,
      targetTop: droppedTop,
      heightLines: widget.settings.lines,
      fallbackIndex: widget.activeLine,
      targetX: viewportX,
      viewportWidth: viewport.width,
    );
    final current = clampRulerIndex(
      widget.lines,
      widget.activeLine,
      widget.settings.lines,
    );
    if (nearest != current) {
      widget.onLineChanged(nearest);
    }
  }

  void _onDragCancel() {
    if (_dragStartTop == null) return;
    setState(() {
      _dragStartTop = null;
      _dragDelta = null;
      _dragViewportX = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    if (!settings.enabled || widget.lines.isEmpty) {
      return const SizedBox.shrink();
    }
    final tokens = QuarkTokens.of(context);
    final palette = widget.palette ?? QuarkReaderPalette.fromTokens(tokens);
    final reduced = reduceMotionOf(context);
    final isDragging = _dragStartTop != null && _dragDelta != null;

    final hasPrev =
        previousRulerIndex(widget.lines, widget.activeLine, settings.lines) !=
            null ||
        (widget.canRetreatBeforeStart && widget.onReachedStart != null);
    final hasNext =
        nextRulerIndex(widget.lines, widget.activeLine, settings.lines) !=
            null ||
        (widget.canAdvanceBeyondEnd && widget.onReachedEnd != null);

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 600.0;
        final viewportHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 600.0;
        final viewport = Size(viewportWidth, viewportHeight);
        final snapped = rulerBandRect(
          lines: widget.lines,
          activeIndex: widget.activeLine,
          heightLines: settings.lines,
          viewportWidth: viewportWidth,
          viewportHeight: viewportHeight,
        );
        if (snapped == null) return const SizedBox.shrink();

        final Rect targetBand;
        if (isDragging) {
          final maxTop = math.max(0.0, viewportHeight - snapped.height);
          final top = (_dragStartTop! + _dragDelta!).clamp(0.0, maxTop);
          targetBand = Rect.fromLTWH(
            snapped.left,
            top,
            snapped.width,
            snapped.height,
          );
        } else {
          targetBand = snapped;
        }

        final duration = reduced || isDragging
            ? Duration.zero
            : QuarkReadingRuler.moveDuration;

        return TweenAnimationBuilder<Rect?>(
          tween: RectTween(end: targetBand),
          duration: duration,
          curve: Curves.easeOutCubic,
          builder: (context, animatedRect, _) {
            final band = animatedRect ?? targetBand;
            final leftColumn = band.right < viewportWidth * 0.75;
            final arrowLeft = leftColumn
                ? math.max(0.0, band.left + tokens.spacingXs)
                : math.max(
                    0.0,
                    band.right -
                        ReadingRulerArrows.pillWidth -
                        tokens.spacingXs,
                  );
            final maxArrowTop = math.max(
              tokens.spacingXs,
              viewportHeight -
                  ReadingRulerArrows.totalHeight -
                  tokens.spacingXs,
            );
            final arrowTop =
                (band.center.dy - ReadingRulerArrows.totalHeight / 2).clamp(
                  tokens.spacingXs,
                  maxArrowTop,
                );

            return Stack(
              fit: StackFit.expand,
              children: [
                IgnorePointer(
                  child: CustomPaint(
                    key: const ValueKey('reading_ruler_overlay'),
                    size: viewport,
                    painter: ReadingRulerPainter(
                      band: band,
                      style: settings.style,
                      bandColor: palette.rulerBandColor(
                        settings.color,
                        settings.strength,
                      ),
                      borderColor: palette.rulerBorderColor(settings.color),
                      dimScrimColor: palette.rulerDimScrimColor(
                        settings.color,
                        settings.strength,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  key: const ValueKey('reading_ruler_band'),
                  left: band.left,
                  top: band.top,
                  width: band.width,
                  height: band.height,
                  child: MouseRegion(
                    opaque: false,
                    cursor: SystemMouseCursors.resizeUpDown,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onVerticalDragStart: (d) => _onDragStart(band, d),
                      onVerticalDragUpdate: _onDragUpdate,
                      onVerticalDragEnd: (_) => _onDragEnd(snapped, viewport),
                      onVerticalDragCancel: _onDragCancel,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
                Positioned(
                  left: arrowLeft,
                  top: arrowTop,
                  child: ReadingRulerArrows(
                    onStepUp: hasPrev ? _stepUp : null,
                    onStepDown: hasNext ? _stepDown : null,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

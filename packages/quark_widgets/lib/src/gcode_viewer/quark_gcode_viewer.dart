// cspell:ignore gcode toolpath
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';
import 'quark_gcode_toolpath.dart';
import 'quark_gcode_viewer/gcode_layer_painter.dart';
import 'quark_gcode_viewer/gcode_layer_scrubber.dart';
import 'quark_gcode_viewer/gcode_viewer_controls.dart';
import 'quark_gcode_viewer/gcode_viewer_stats.dart';

/// A G-code toolpath seen from above one layer at a time, with a layer
/// scrubber (#3229): the layer's extrusions, the layer under it faintly,
/// and its travel moves when [showTravels] is on.
///
/// Controls:
/// - **Touch:** drag moves, pinch zooms, double-tap resets.
/// - **Mouse and trackpad:** drag moves, the wheel or a pinch zooms.
/// - **Keyboard,** once the canvas has focus: up and down arrows (or Page
///   Up and Page Down) change the layer, Home and End jump to the first and
///   last, `+` and `-` zoom, `0` resets.
///
/// The zoom and pan are view state, like a scroll offset, so the viewer
/// keeps them and resets them when [toolpath] changes. The layer showing and
/// whether travels show are the caller's: [layer] and [showTravels] in,
/// [onLayerChanged] and [onShowTravelsChanged] out. Nothing moves on its
/// own, so there is no motion to reduce.
///
/// States: a loader while [isLoading], with a bar for [loadProgress] when
/// it is known; [error] with a Retry button; "Nothing to show" when
/// [toolpath] is null or has no layers; otherwise the layer. The viewer
/// fills the space it is given, so give it a bounded height. The scrubber
/// and stats take at most half of it and scroll past that.
///
/// Key prefixes: `gcode_viewer_canvas`, `gcode_viewer_retry`,
/// `gcode_viewer_progress`, plus those of `GcodeViewerControls`
/// (`gcode_viewer_travels_toggle`, `gcode_viewer_zoom_in`,
/// `gcode_viewer_zoom_out`, `gcode_viewer_reset`), `GcodeLayerScrubber`
/// (`gcode_viewer_layer_down`, `gcode_viewer_layer_slider`,
/// `gcode_viewer_layer_up`, `gcode_viewer_layer_label`) and
/// `GcodeViewerStats` (`gcode_viewer_size`, `gcode_viewer_layers`,
/// `gcode_viewer_truncated`, `gcode_viewer_status`, `gcode_viewer_hint`).
///
/// ```dart
/// QuarkGcodeViewer(
///   toolpath: controller.toolpath,
///   isLoading: controller.isLoading,
///   loadProgress: controller.progress,
///   error: errorText,
///   onRetry: controller.load,
///   layer: controller.layer,
///   onLayerChanged: controller.setLayer,
///   showTravels: controller.showTravels,
///   onShowTravelsChanged: controller.setShowTravels,
/// );
/// ```
class QuarkGcodeViewer extends StatefulWidget {
  /// Creates a viewer for [toolpath].
  const QuarkGcodeViewer({
    required this.toolpath,
    this.layer = 0,
    this.onLayerChanged,
    this.showTravels = false,
    this.onShowTravelsChanged,
    this.isLoading = false,
    this.loadProgress,
    this.error,
    this.onRetry,
    this.statusLabel,
    super.key,
  });

  /// The toolpath; `QuarkGcodeParser` makes one from a file's bytes. Null
  /// shows the empty state.
  final QuarkGcodeToolpath? toolpath;

  /// The index of the layer showing, from 0 at the bottom. Clamped to the
  /// toolpath's layers.
  final int layer;

  /// Called with the layer index picked on the scrubber or with the keys.
  /// Null disables both.
  final ValueChanged<int>? onLayerChanged;

  /// Whether the layer's travel moves are drawn.
  final bool showTravels;

  /// Called with the opposite of [showTravels] by its button. Null disables
  /// it.
  final ValueChanged<bool>? onShowTravelsChanged;

  /// Whether the file is still being read, which shows a loader.
  final bool isLoading;

  /// How much of the file has been read while [isLoading], from 0 to 1;
  /// null when it is not known.
  final double? loadProgress;

  /// Why the toolpath could not be shown, rendered as given with a Retry
  /// button; null when it loaded. The caller composes the sentence.
  final String? error;

  /// Called by Retry under [error]. Null leaves the button out.
  final VoidCallback? onRetry;

  /// A line about the file, shown with the stats; null shows nothing.
  final String? statusLabel;

  /// How much one zoom button or key press zooms.
  static const double zoomStep = 1.25;

  /// The closest and farthest the view zooms, against the fitted view.
  static const double minZoom = 0.5, maxZoom = 200;

  @override
  State<QuarkGcodeViewer> createState() => _QuarkGcodeViewerState();
}

class _QuarkGcodeViewerState extends State<QuarkGcodeViewer> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'QuarkGcodeViewer');
  double _zoom = 1;
  Offset _pan = Offset.zero;
  bool _focused = false;
  Offset _lastFocal = Offset.zero;
  double _lastScale = 1;
  Size _size = Size.zero;

  @override
  void didUpdateWidget(QuarkGcodeViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.toolpath, widget.toolpath)) _reset();
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _reset() {
    _zoom = 1;
    _pan = Offset.zero;
  }

  /// Zooms by [factor] keeping the point under [focal] still; the canvas
  /// center when null.
  void _zoomBy(double factor, [Offset? focal]) {
    final zoom = (_zoom * factor).clamp(
      QuarkGcodeViewer.minZoom,
      QuarkGcodeViewer.maxZoom,
    );
    if (zoom == _zoom) return;
    final center = _size.center(Offset.zero);
    final from = (focal ?? center) - center;
    setState(() {
      _pan = from - (from - _pan) * (zoom / _zoom);
      _zoom = zoom;
    });
  }

  void _setLayer(int layer, int count) {
    final onLayerChanged = widget.onLayerChanged;
    final next = layer.clamp(0, count - 1);
    if (onLayerChanged != null && next != widget.layer) onLayerChanged(next);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event, int count) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final layer = widget.layer.clamp(0, count - 1);
    final target = switch (key) {
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.pageUp => layer + 1,
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.pageDown => layer - 1,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => count - 1,
      _ => null,
    };
    if (target != null) {
      if (widget.onLayerChanged == null) return KeyEventResult.ignored;
      _setLayer(target, count);
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.ignored;
    final character = event.character;
    if (key == LogicalKeyboardKey.numpadAdd ||
        character == '+' ||
        character == '=') {
      _zoomBy(QuarkGcodeViewer.zoomStep);
    } else if (key == LogicalKeyboardKey.numpadSubtract || character == '-') {
      _zoomBy(1 / QuarkGcodeViewer.zoomStep);
    } else if (character == '0') {
      setState(_reset);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final onRetry = widget.onRetry;
    final toolpath = widget.toolpath;
    if (widget.isLoading) {
      final progress = widget.loadProgress;
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingMd,
          children: [
            const QuarkLoader(),
            if (progress != null)
              SizedBox(
                width: 200,
                child: LinearProgressIndicator(
                  key: const ValueKey('gcode_viewer_progress'),
                  value: progress.clamp(0, 1),
                ),
              ),
          ],
        ),
      );
    }
    if (error != null) {
      return EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: error,
        action: onRetry == null
            ? null
            : FilledButton(
                key: const ValueKey('gcode_viewer_retry'),
                onPressed: onRetry,
                child: const Text('Retry'),
              ),
      );
    }
    if (toolpath == null || toolpath.isEmpty) {
      return const EmptyStateWidget(
        icon: QuarkIcons.shapes,
        headline: 'Nothing to show',
        subtext: 'This file has no printing moves to draw.',
      );
    }
    final count = toolpath.layers.length;
    final layer = widget.layer.clamp(0, count - 1);
    final onLayerChanged = widget.onLayerChanged;
    return LayoutBuilder(
      builder: (context, outer) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      _size = constraints.biggest;
                      return Semantics(
                        label:
                            'Print layer ${layer + 1} of $count, seen from '
                            'above. Up and down arrows change the layer.',
                        child: Focus(
                          focusNode: _focusNode,
                          onKeyEvent: (node, event) =>
                              _onKey(node, event, count),
                          onFocusChange: (focused) =>
                              setState(() => _focused = focused),
                          child: Listener(
                            onPointerDown: (_) => _focusNode.requestFocus(),
                            onPointerSignal: (event) {
                              if (event is! PointerScrollEvent) return;
                              GestureBinding.instance.pointerSignalResolver
                                  .register(event, (event) {
                                    final scroll = event as PointerScrollEvent;
                                    _zoomBy(
                                      math
                                          .pow(1.002, -scroll.scrollDelta.dy)
                                          .toDouble(),
                                      scroll.localPosition,
                                    );
                                  });
                            },
                            child: GestureDetector(
                              key: const ValueKey('gcode_viewer_canvas'),
                              behavior: HitTestBehavior.opaque,
                              onDoubleTap: () => setState(_reset),
                              onScaleStart: (details) {
                                _lastFocal = details.localFocalPoint;
                                _lastScale = 1;
                              },
                              onScaleUpdate: (details) {
                                final delta =
                                    details.localFocalPoint - _lastFocal;
                                _lastFocal = details.localFocalPoint;
                                setState(() => _pan += delta);
                                if (details.scale != _lastScale &&
                                    details.scale > 0) {
                                  _zoomBy(
                                    details.scale / _lastScale,
                                    details.localFocalPoint,
                                  );
                                  _lastScale = details.scale;
                                }
                              },
                              child: DecoratedBox(
                                position: DecorationPosition.foreground,
                                decoration: BoxDecoration(
                                  border: _focused
                                      ? Border.all(
                                          color: tokens.focus,
                                          width: tokens.focusRingWidth,
                                        )
                                      : null,
                                ),
                                child: CustomPaint(
                                  size: _size,
                                  painter: GcodeLayerPainter(
                                    toolpath: toolpath,
                                    layer: layer,
                                    zoom: _zoom,
                                    pan: _pan,
                                    showTravels: widget.showTravels,
                                    extrusionColor: tokens.primary,
                                    travelColor: tokens.mutedForeground,
                                    belowColor: tokens.foreground.withValues(
                                      alpha: 0.15,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Positioned(
                  top: tokens.spacingSm,
                  right: tokens.spacingSm,
                  child: GcodeViewerControls(
                    showTravels: widget.showTravels,
                    onShowTravelsChanged: widget.onShowTravelsChanged,
                    onZoomIn: () => _zoomBy(QuarkGcodeViewer.zoomStep),
                    onZoomOut: () => _zoomBy(1 / QuarkGcodeViewer.zoomStep),
                    onReset: () => setState(_reset),
                  ),
                ),
              ],
            ),
          ),
          // At most half the height, so large text or a narrow screen
          // never squeezes the canvas out.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: outer.maxHeight / 2),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GcodeLayerScrubber(
                    layer: layer,
                    layerCount: count,
                    z: toolpath.layers[layer].z,
                    onLayerChanged: onLayerChanged == null
                        ? null
                        : (index) => _setLayer(index, count),
                  ),
                  GcodeViewerStats(
                    toolpath: toolpath,
                    statusLabel: widget.statusLabel,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// cspell:ignore gcode toolpath
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_bar_icon_button.dart';
import '../../theme/quark_tokens.dart';

/// The buttons floating over a `QuarkGcodeViewer`'s canvas: travels, zoom
/// in, zoom out and reset view, stacked in a card so they read over any
/// toolpath.
///
/// Key prefixes: `gcode_viewer_travels_toggle`, `gcode_viewer_zoom_in`,
/// `gcode_viewer_zoom_out` and `gcode_viewer_reset`.
///
/// ```dart
/// GcodeViewerControls(
///   showTravels: false,
///   onShowTravelsChanged: setShowTravels,
///   onZoomIn: zoomIn,
///   onZoomOut: zoomOut,
///   onReset: reset,
/// );
/// ```
class GcodeViewerControls extends StatelessWidget {
  /// Creates the controls.
  const GcodeViewerControls({
    required this.showTravels,
    required this.onShowTravelsChanged,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onReset,
    super.key,
  });

  /// Whether travels are drawn, shown as the toggle's selected state.
  final bool showTravels;

  /// Called with the opposite of [showTravels] when the toggle is tapped.
  /// Null disables the toggle.
  final ValueChanged<bool>? onShowTravelsChanged;

  /// Zooms in on the center.
  final VoidCallback onZoomIn;

  /// Zooms out from the center.
  final VoidCallback onZoomOut;

  /// Fits the toolpath to the canvas again.
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onShowTravelsChanged = this.onShowTravelsChanged;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.card.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          QuarkBarIconButton(
            key: const ValueKey('gcode_viewer_travels_toggle'),
            icon: QuarkIcons.travel_moves,
            tooltip: 'Travel moves',
            selected: showTravels,
            onPressed: onShowTravelsChanged == null
                ? null
                : () => onShowTravelsChanged(!showTravels),
          ),
          QuarkBarIconButton(
            key: const ValueKey('gcode_viewer_zoom_in'),
            icon: QuarkIcons.zoom_in,
            tooltip: 'Zoom in',
            onPressed: onZoomIn,
          ),
          QuarkBarIconButton(
            key: const ValueKey('gcode_viewer_zoom_out'),
            icon: QuarkIcons.zoom_out,
            tooltip: 'Zoom out',
            onPressed: onZoomOut,
          ),
          QuarkBarIconButton(
            key: const ValueKey('gcode_viewer_reset'),
            icon: QuarkIcons.fit_screen,
            tooltip: 'Reset view',
            onPressed: onReset,
          ),
        ],
      ),
    );
  }
}

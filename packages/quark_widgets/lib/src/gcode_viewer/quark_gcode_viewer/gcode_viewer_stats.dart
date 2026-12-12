// cspell:ignore gcode toolpath
import 'package:material_ui/material_ui.dart';

import '../../model_viewer/quark_model_viewer/model_viewer_stats.dart'
    show formatModelLength;
import '../../theme/quark_tokens.dart';
import '../quark_gcode_toolpath.dart';

/// The strip under a `QuarkGcodeViewer`'s scrubber: the print's footprint
/// and height in millimeters, its layer count, whether only part of the
/// file was read, the caller's status line, and how to move the view. The
/// parts wrap onto more lines when the width runs out.
///
/// Key prefixes: `gcode_viewer_size`, `gcode_viewer_layers`,
/// `gcode_viewer_truncated`, `gcode_viewer_status` and `gcode_viewer_hint`.
///
/// ```dart
/// GcodeViewerStats(toolpath: toolpath, statusLabel: 'GCODE · 12 MB');
/// ```
class GcodeViewerStats extends StatelessWidget {
  /// Creates the strip for [toolpath].
  const GcodeViewerStats({required this.toolpath, this.statusLabel, super.key});

  /// The toolpath described; it has at least one layer.
  final QuarkGcodeToolpath toolpath;

  /// A line from the caller, shown after the counts; null shows nothing.
  final String? statusLabel;

  /// The touch, mouse and keyboard controls, spelled out.
  static const String hint =
      'Drag to move. Pinch or scroll to zoom. Up and down arrows change the '
      'layer.';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final status = statusLabel;
    final bounds = toolpath.bounds;
    final layers = toolpath.layers;
    final strong = TextStyle(fontSize: 12, color: tokens.foreground);
    final muted = TextStyle(fontSize: 12, color: tokens.mutedForeground);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.sidebar,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
        child: Wrap(
          spacing: tokens.spacingLg,
          runSpacing: tokens.spacingXs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'X ${formatModelLength(bounds.width)} · '
              'Y ${formatModelLength(bounds.height)} · '
              'Z ${formatModelLength(layers.last.z)} mm',
              key: const ValueKey('gcode_viewer_size'),
              style: strong,
            ),
            Text(
              '${layers.length} ${layers.length == 1 ? 'layer' : 'layers'}',
              key: const ValueKey('gcode_viewer_layers'),
              style: strong,
            ),
            if (toolpath.isTruncated)
              Text(
                'Large file: showing the lower layers only',
                key: const ValueKey('gcode_viewer_truncated'),
                style: TextStyle(fontSize: 12, color: tokens.warning),
              ),
            if (status != null)
              Text(
                status,
                key: const ValueKey('gcode_viewer_status'),
                style: muted,
              ),
            Text(hint, key: const ValueKey('gcode_viewer_hint'), style: muted),
          ],
        ),
      ),
    );
  }
}

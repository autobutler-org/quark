// cspell:ignore gcode
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_bar_icon_button.dart';
import '../../theme/quark_tokens.dart';

/// The layer scrubber under a `QuarkGcodeViewer`'s canvas: a step down, a
/// slider across every layer, a step up, and which layer is showing at what
/// height.
///
/// Key prefixes: `gcode_viewer_layer_down`, `gcode_viewer_layer_slider`,
/// `gcode_viewer_layer_up` and `gcode_viewer_layer_label`.
///
/// ```dart
/// GcodeLayerScrubber(
///   layer: 11,
///   layerCount: 240,
///   z: 2.4,
///   onLayerChanged: setLayer,
/// );
/// ```
class GcodeLayerScrubber extends StatelessWidget {
  /// Creates the scrubber at [layer].
  const GcodeLayerScrubber({
    required this.layer,
    required this.layerCount,
    required this.z,
    required this.onLayerChanged,
    super.key,
  });

  /// The index of the layer showing, from 0.
  final int layer;

  /// How many layers there are; at least 1.
  final int layerCount;

  /// The showing layer's height in millimeters.
  final double z;

  /// Called with the index picked. Null disables the scrubber.
  final ValueChanged<int>? onLayerChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onLayerChanged = this.onLayerChanged;
    final last = layerCount - 1;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              QuarkBarIconButton(
                key: const ValueKey('gcode_viewer_layer_down'),
                icon: QuarkIcons.chevron_left,
                tooltip: 'Layer below',
                onPressed: onLayerChanged == null || layer <= 0
                    ? null
                    : () => onLayerChanged(layer - 1),
              ),
              Expanded(
                child: Slider(
                  key: const ValueKey('gcode_viewer_layer_slider'),
                  min: 0,
                  max: last > 0 ? last.toDouble() : 1,
                  divisions: last > 0 ? last : null,
                  value: layer.toDouble(),
                  semanticFormatterCallback: (value) =>
                      'Layer ${value.round() + 1} of $layerCount',
                  onChanged: onLayerChanged == null || last <= 0
                      ? null
                      : (value) => onLayerChanged(value.round().clamp(0, last)),
                ),
              ),
              QuarkBarIconButton(
                key: const ValueKey('gcode_viewer_layer_up'),
                icon: QuarkIcons.chevron_right,
                tooltip: 'Layer above',
                onPressed: onLayerChanged == null || layer >= last
                    ? null
                    : () => onLayerChanged(layer + 1),
              ),
            ],
          ),
          Text(
            'Layer ${layer + 1} of $layerCount · Z ${z.toStringAsFixed(2)} mm',
            key: const ValueKey('gcode_viewer_layer_label'),
            style: Theme.of(context).textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

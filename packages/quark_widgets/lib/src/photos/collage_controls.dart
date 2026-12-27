import 'package:material_ui/material_ui.dart';

import '../core/quark_segmented_choice.dart';
import '../models/collage_layout.dart';
import '../theme/quark_tokens.dart';
import 'collage_controls/collage_color_swatch.dart';
import 'collage_controls/collage_layout_option.dart';

/// The settings of a collage (#4190): its layout, its shape (square, 4:5 or
/// 16:9), and its border's width and color.
///
/// Every value is the caller's, passed in and changed through a callback.
/// [borderColors] are the colors offered, each with its name.
///
/// Key prefixes: `collage_layout_<id>` on each layout,
/// `collage_aspect_<id>` on each shape, `collage_border_width` on the
/// slider, and `collage_border_color_<index>` on each color.
///
/// ```dart
/// CollageControls(
///   layouts: CollageLayout.forPhotos(photos.length),
///   layout: controller.layout,
///   onLayoutChanged: controller.setLayout,
///   aspect: controller.aspect,
///   onAspectChanged: controller.setAspect,
///   borderFraction: controller.border,
///   onBorderChanged: controller.setBorder,
///   borderColors: const [(color: Colors.white, label: 'White')],
///   borderColor: controller.borderColor,
///   onBorderColorChanged: controller.setBorderColor,
/// );
/// ```
class CollageControls extends StatelessWidget {
  /// Creates the controls.
  const CollageControls({
    required this.layouts,
    required this.layout,
    required this.onLayoutChanged,
    required this.aspect,
    required this.onAspectChanged,
    required this.borderFraction,
    required this.onBorderChanged,
    required this.borderColors,
    required this.borderColor,
    required this.onBorderColorChanged,
    super.key,
  });

  /// The widest border, as a fraction of the collage's short side.
  static const double maxBorderFraction = .05;

  /// The layouts offered.
  final List<CollageLayout> layouts;

  /// The layout picked now.
  final CollageLayout layout;

  /// Called with the layout tapped.
  final ValueChanged<CollageLayout> onLayoutChanged;

  /// The shape picked now.
  final CollageAspect aspect;

  /// Called with the shape tapped.
  final ValueChanged<CollageAspect> onAspectChanged;

  /// The border's width, 0 to [maxBorderFraction] of the short side.
  final double borderFraction;

  /// Called as the border slider moves.
  final ValueChanged<double> onBorderChanged;

  /// The border colors offered, each with its name.
  final List<({Color color, String label})> borderColors;

  /// The border color picked now.
  final Color borderColor;

  /// Called with the color tapped.
  final ValueChanged<Color> onBorderColorChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final labelStyle = Theme.of(context).textTheme.labelLarge;
    return Padding(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: tokens.spacingSm,
        children: [
          Text('Layout', style: labelStyle),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              for (final option in layouts)
                CollageLayoutOption(
                  key: ValueKey('collage_layout_${option.id}'),
                  layout: option,
                  selected: option.id == layout.id,
                  onTap: () => onLayoutChanged(option),
                ),
            ],
          ),
          Text('Shape', style: labelStyle),
          QuarkSegmentedChoice<CollageAspect>(
            segments: [
              for (final option in CollageAspect.values)
                ButtonSegment(
                  value: option,
                  tooltip: 'Make the collage ${option.label.toLowerCase()}',
                  label: Text(
                    option.label,
                    key: ValueKey('collage_aspect_${option.id}'),
                  ),
                ),
            ],
            selected: aspect,
            onChanged: onAspectChanged,
          ),
          Text('Border', style: labelStyle),
          Tooltip(
            message: 'Border width',
            child: Slider(
              key: const ValueKey('collage_border_width'),
              value: borderFraction.clamp(0, maxBorderFraction),
              max: maxBorderFraction,
              label: 'Border width',
              semanticFormatterCallback: (value) =>
                  'Border width ${(value / maxBorderFraction * 100).round()}%',
              onChanged: onBorderChanged,
            ),
          ),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              for (var i = 0; i < borderColors.length; i++)
                CollageColorSwatch(
                  key: ValueKey('collage_border_color_$i'),
                  color: borderColors[i].color,
                  label: '${borderColors[i].label} border',
                  selected: borderColors[i].color == borderColor,
                  onTap: () => onBorderColorChanged(borderColors[i].color),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

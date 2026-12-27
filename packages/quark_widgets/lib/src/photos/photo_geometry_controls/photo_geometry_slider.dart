import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One slider of the photo geometry editor, from -1 to 1 with 0 at rest:
/// its name and value above it, and a line under it saying what moving it
/// right does.
class PhotoGeometrySlider extends StatelessWidget {
  /// Creates the slider.
  const PhotoGeometrySlider({
    required this.id,
    required this.label,
    required this.caption,
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// Names the slider's key, `photo_geometry_<id>`.
  final String id;

  /// The slider's name.
  final String label;

  /// What moving it right does.
  final String caption;

  /// The value, from -1 to 1.
  final double value;

  /// Called with the new value as the slider moves.
  final ValueChanged<double> onChanged;

  static String _format(double value) {
    final shown = (value * 100).round();
    return shown > 0 ? '+$shown' : '$shown';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: textTheme.labelLarge)),
            Text(
              _format(value),
              style: textTheme.labelLarge?.copyWith(
                color: tokens.mutedForeground,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        Slider(
          key: ValueKey('photo_geometry_$id'),
          min: -1,
          max: 1,
          divisions: 200,
          value: value.clamp(-1.0, 1.0),
          label: label,
          semanticFormatterCallback: (v) => '$label ${_format(v)}',
          onChanged: onChanged,
        ),
        Text(
          caption,
          style: textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
        ),
      ],
    );
  }
}

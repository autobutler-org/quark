import 'package:material_ui/material_ui.dart';

import '../../models/collection_rules_value.dart';
import '../../theme/quark_tokens.dart';
import 'collection_number_field.dart';

/// `CollectionRulesForm`'s size and shape rule: the smallest and largest
/// width and height in pixels, and a shape chosen from
/// [CollectionShape.presets]. Rules the form does not offer a chip for,
/// written some other way, show as a selected "Custom shape" chip and are
/// kept until another shape is chosen.
///
/// Key prefixes: `collection_dimensions_min_width`,
/// `collection_dimensions_max_width`, `collection_dimensions_min_height` and
/// `collection_dimensions_max_height` on the bounds, and
/// `collection_dimensions_shape_<slug>` on each shape chip, with `any` and
/// `custom`.
class CollectionDimensionsFields extends StatelessWidget {
  /// Creates the fields over [value].
  const CollectionDimensionsFields({
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// The rule as it stands.
  final CollectionDimensions value;

  /// Called with the changed rule.
  final ValueChanged<CollectionDimensions> onChanged;

  static const _labels = {
    CollectionSide.minWidth: ('min_width', 'Min width'),
    CollectionSide.maxWidth: ('max_width', 'Max width'),
    CollectionSide.minHeight: ('min_height', 'Min height'),
    CollectionSide.maxHeight: ('max_height', 'Max height'),
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final preset = CollectionShape.presetFor(
      value.aspect,
      value.aspectTolerance,
    );
    Widget bound(CollectionSide side) => Expanded(
      child: CollectionNumberField(
        key: ValueKey('collection_dimensions_${_labels[side]!.$1}'),
        label: _labels[side]!.$2,
        value: value[side],
        onChanged: (pixels) => onChanged(value.withSide(side, pixels)),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (low, high) in [
          (CollectionSide.minWidth, CollectionSide.maxWidth),
          (CollectionSide.minHeight, CollectionSide.maxHeight),
        ])
          Row(
            children: [
              bound(low),
              SizedBox(width: tokens.spacingSm),
              bound(high),
            ],
          ),
        SizedBox(height: tokens.spacingXs),
        Text(
          "In pixels. Photos Quark hasn't measured yet are left out.",
          style: TextStyle(color: tokens.mutedForeground),
        ),
        SizedBox(height: tokens.spacingSm),
        Wrap(
          spacing: tokens.spacingXs,
          runSpacing: tokens.spacingXs,
          children: [
            ChoiceChip(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: const ValueKey('collection_dimensions_shape_any'),
              label: const Text('Any shape'),
              selected: value.aspect == null,
              onSelected: (_) => onChanged(value.withShape(null)),
            ),
            for (final shape in CollectionShape.presets)
              ChoiceChip(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('collection_dimensions_shape_${shape.slug}'),
                label: Text(shape.label),
                selected: shape == preset,
                onSelected: (_) => onChanged(value.withShape(shape)),
              ),
            if (value.aspect != null && preset == null)
              const ChoiceChip(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('collection_dimensions_shape_custom'),
                label: Text('Custom shape'),
                selected: true,
              ),
          ],
        ),
      ],
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../models/photo_adjustments.dart';
import '../theme/quark_tokens.dart';
import 'photo_adjust_controls/photo_adjust_slider.dart';

/// The light and color sliders of the photo editor (#4204): highlights,
/// shadows, whites, blacks and local contrast under **Light**, vibrance and
/// tint under **Color**, each from -100 to 100 around 0.
///
/// The adjustments are the caller's: [adjustments] in, [onChanged] out with
/// the whole new set as a slider moves. **Reset** sets every slider back to
/// 0 through [onChanged], and shows only while something is set. The widget
/// lays out its rows in a column and does not scroll; the caller puts it in
/// a scroll view when the room is short.
///
/// Key prefixes: `photo_adjust_slider_<jsonKey>` on each slider (for example
/// `photo_adjust_slider_shadows`), `photo_adjust_group_<group>` on each
/// heading, and `photo_adjust_reset`.
///
/// ```dart
/// PhotoAdjustControls(
///   adjustments: controller.adjustments,
///   onChanged: controller.setAdjustments,
/// );
/// ```
class PhotoAdjustControls extends StatelessWidget {
  /// Creates the sliders at [adjustments].
  const PhotoAdjustControls({
    required this.adjustments,
    required this.onChanged,
    this.onChangeEnd,
    super.key,
  });

  /// The value of every slider.
  final PhotoAdjustments adjustments;

  /// Called with the adjustments after a slider moves or Reset.
  final ValueChanged<PhotoAdjustments> onChanged;

  /// Called as a slider is let go, which closes one drag into one step of
  /// the editor's history. Null when the caller does not care.
  final VoidCallback? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final heading = Theme.of(context).textTheme.titleSmall;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final group in PhotoAdjustmentGroup.values) ...[
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingSm),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      group.label,
                      key: ValueKey('photo_adjust_group_${group.name}'),
                      style: heading,
                    ),
                  ),
                  if (group == PhotoAdjustmentGroup.values.first &&
                      !adjustments.isIdentity)
                    TextButton(
                      key: const ValueKey('photo_adjust_reset'),
                      onPressed: () => onChanged(const PhotoAdjustments()),
                      child: const Text('Reset'),
                    ),
                ],
              ),
            ),
            for (final adjustment in PhotoAdjustment.values)
              if (adjustment.group == group)
                PhotoAdjustSlider(
                  adjustment: adjustment,
                  value: adjustments[adjustment],
                  onChanged: (value) =>
                      onChanged(adjustments.withValue(adjustment, value)),
                  onChangeEnd: onChangeEnd,
                ),
          ],
        ],
      ),
    );
  }
}

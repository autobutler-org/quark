import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import 'reader_light_step_button.dart';

/// One stepped light-adjustment row inside `QuarkReaderLightControl`: a
/// heading with its current plain-language [statusLabel] (and an optional
/// [trailingAction], such as **Match device**), above a stepped `Slider`
/// flanked by two large square [ReaderLightStepButton]s.
class ReaderLightSliderRow extends StatelessWidget {
  /// Creates a stepped slider row for a light setting.
  const ReaderLightSliderRow({
    required this.label,
    required this.statusLabel,
    required this.step,
    required this.stepCount,
    required this.buttonSize,
    required this.downKey,
    required this.downIcon,
    required this.downTooltip,
    required this.sliderKey,
    required this.upKey,
    required this.upIcon,
    required this.upTooltip,
    required this.describeStep,
    required this.onChanged,
    this.emitSameStep = false,
    this.trailingAction,
    super.key,
  }) : assert(stepCount >= 2, 'a light row needs at least two steps'),
       assert(step >= 0 && step < stepCount, 'step must be in the table');

  /// Heading over the row, also exposed as the slider's accessibility label.
  final String label;

  /// Plain-language description of the current value shown opposite [label].
  final String statusLabel;

  /// Optional action shown beside [statusLabel], such as **Match device**.
  final Widget? trailingAction;

  /// Current zero-based step index.
  final int step;

  /// Total number of discrete steps (`>= 2`).
  final int stepCount;

  /// Square dimension of the flanking step buttons.
  final double buttonSize;

  /// Key for the decrease button.
  final Key downKey;

  /// Icon drawn on the decrease button.
  final IconData downIcon;

  /// Tooltip and semantics label for the decrease button.
  final String downTooltip;

  /// Key for the stepped slider.
  final Key sliderKey;

  /// Key for the increase button.
  final Key upKey;

  /// Icon drawn on the increase button.
  final IconData upIcon;

  /// Tooltip and semantics label for the increase button.
  final String upTooltip;

  /// Formats any zero-based step index for screen-reader slider announcements.
  final String Function(int step) describeStep;

  /// Called when the user selects a step via the buttons or slider.
  final ValueChanged<int> onChanged;

  /// Whether dragging or tapping the slider onto [step] should still call
  /// [onChanged] (for example, pinning the current device brightness step as
  /// an explicit override).
  final bool emitSameStep;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final maxStep = stepCount - 1;
    final trailing = trailingAction;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          children: [
            Semantics(
              header: true,
              child: Text(
                label,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: tokens.spacingSm,
              children: [
                Text(
                  statusLabel,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
                ?trailing,
              ],
            ),
          ],
        ),
        Row(
          children: [
            ReaderLightStepButton(
              key: downKey,
              icon: downIcon,
              tooltip: downTooltip,
              size: buttonSize,
              onPressed: step > 0 ? () => onChanged(step - 1) : null,
            ),
            Expanded(
              child: MergeSemantics(
                child: Semantics(
                  label: label,
                  child: Slider(
                    key: sliderKey,
                    value: step.toDouble(),
                    max: maxStep.toDouble(),
                    divisions: maxStep,
                    semanticFormatterCallback: (value) =>
                        describeStep(value.round().clamp(0, maxStep)),
                    onChanged: (value) {
                      final next = value.round().clamp(0, maxStep);
                      if (emitSameStep || next != step) onChanged(next);
                    },
                  ),
                ),
              ),
            ),
            ReaderLightStepButton(
              key: upKey,
              icon: upIcon,
              tooltip: upTooltip,
              size: buttonSize,
              onPressed: step < maxStep ? () => onChanged(step + 1) : null,
            ),
          ],
        ),
      ],
    );
  }
}

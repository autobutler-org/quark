import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import 'quark_reader_text_size_control/reader_size_button.dart';

/// The text size control in a book reader's "Text and page" panel: a
/// "Text size" heading, an A− button, a slider over every step, and an A+
/// button, each a large target.
///
/// It holds no size of its own. [step] is where the caller's size sits in
/// its table of [stepCount] sizes, and every change calls [onChanged] with
/// the next step: one down or up for the buttons, the step under the thumb
/// for the slider. A button at the end of the table is disabled.
///
/// Key prefixes: `reader_size_down`, `reader_size_up` and
/// `reader_size_slider`.
///
/// ```dart
/// QuarkReaderTextSizeControl(
///   step: settings.textSizeStep,
///   stepCount: ReaderConfig.textSizes.length,
///   onChanged: controller.setTextSizeStep,
/// );
/// ```
class QuarkReaderTextSizeControl extends StatelessWidget {
  /// Creates the control at [step] of [stepCount].
  const QuarkReaderTextSizeControl({
    required this.step,
    required this.stepCount,
    required this.onChanged,
    this.label = 'Text size',
    super.key,
  }) : assert(stepCount >= 2, 'a size control needs at least two steps'),
       assert(step >= 0 && step < stepCount, 'step must be in the table');

  /// The square every button takes: larger than the 48dp minimum, for
  /// readers who find small targets hard.
  static const double buttonSize = 56;

  /// The current step, from 0 (smallest) to `stepCount - 1`.
  final int step;

  /// How many sizes there are to step through.
  final int stepCount;

  /// Called with the step to move to.
  final ValueChanged<int> onChanged;

  /// The heading over the control.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final description = 'Size ${step + 1} of $stepCount';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: tokens.spacingSm,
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
            Text(
              description,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
          ],
        ),
        Row(
          children: [
            ReaderSizeButton(
              key: const ValueKey('reader_size_down'),
              glyph: 'A−',
              glyphSize: 16,
              tooltip: 'Smaller text',
              size: buttonSize,
              onPressed: step > 0 ? () => onChanged(step - 1) : null,
            ),
            Expanded(
              child: MergeSemantics(
                child: Semantics(
                  label: label,
                  child: Slider(
                    key: const ValueKey('reader_size_slider'),
                    value: step.toDouble(),
                    max: (stepCount - 1).toDouble(),
                    divisions: stepCount - 1,
                    semanticFormatterCallback: (value) =>
                        '${value.round() + 1} of $stepCount',
                    onChanged: (value) {
                      final next = value.round();
                      if (next != step) onChanged(next);
                    },
                  ),
                ),
              ),
            ),
            ReaderSizeButton(
              key: const ValueKey('reader_size_up'),
              glyph: 'A+',
              glyphSize: 26,
              tooltip: 'Larger text',
              size: buttonSize,
              onPressed: step < stepCount - 1
                  ? () => onChanged(step + 1)
                  : null,
            ),
          ],
        ),
      ],
    );
  }
}

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'quark_reader_light_control/reader_light_step_button.dart';

/// The warmth light control in a book reader's "Text and page" panel (#4861):
/// a "Warmth" heading with its current plain-language level ("Off", "1 of 10"
/// through "10 of 10"), a large 56x56 dp Cooler button, a stepped slider, and
/// a large 56x56 dp Warmer button.
///
/// It holds no state of its own. [warmthStep] is where the caller's warmth
/// sits in its table of [warmthStepCount] steps (0 is off), and every change
/// reports the next step through [onWarmthChanged]. Buttons at the ends of
/// the range are disabled. Changes apply immediately without animation, so
/// reduced motion is honored natively.
///
/// Key prefixes: `reader_warmth_down`, `reader_warmth_slider`, and
/// `reader_warmth_up`.
///
/// ```dart
/// QuarkReaderLightControl(
///   warmthStep: settings.warmthStep,
///   warmthStepCount: ReaderConfig.warmthSteps.length,
///   onWarmthChanged: controller.setWarmthStep,
/// );
/// ```
class QuarkReaderLightControl extends StatelessWidget {
  /// Creates the light control at [warmthStep] of [warmthStepCount].
  const QuarkReaderLightControl({
    required this.warmthStep,
    required this.warmthStepCount,
    required this.onWarmthChanged,
    this.label = 'Warmth',
    super.key,
  }) : assert(
         warmthStepCount >= 2,
         'a warmth control needs at least two steps',
       ),
       assert(
         warmthStep >= 0 && warmthStep < warmthStepCount,
         'warmthStep must be in the table',
       );

  /// The square each Cooler/Warmer button takes: larger than the 48dp minimum,
  /// matching `QuarkReaderTextSizeControl.buttonSize`.
  static const double buttonSize = 56;

  /// The current warmth step, from 0 (off) to `warmthStepCount - 1`.
  final int warmthStep;

  /// How many warmth steps there are, including step 0 (off).
  final int warmthStepCount;

  /// Called with the step to move to.
  final ValueChanged<int> onWarmthChanged;

  /// The heading over the warmth control.
  final String label;

  String _describeStep(int step) =>
      step == 0 ? 'Off' : '$step of ${warmthStepCount - 1}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final maxStep = warmthStepCount - 1;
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
              _describeStep(warmthStep),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
          ],
        ),
        Row(
          children: [
            ReaderLightStepButton(
              key: const ValueKey('reader_warmth_down'),
              icon: QuarkIcons.remove,
              tooltip: 'Cooler',
              size: buttonSize,
              onPressed: warmthStep > 0
                  ? () => onWarmthChanged(warmthStep - 1)
                  : null,
            ),
            Expanded(
              child: MergeSemantics(
                child: Semantics(
                  label: label,
                  child: Slider(
                    key: const ValueKey('reader_warmth_slider'),
                    value: warmthStep.toDouble(),
                    max: maxStep.toDouble(),
                    divisions: maxStep,
                    semanticFormatterCallback: (value) =>
                        _describeStep(value.round()),
                    onChanged: (value) {
                      final next = value.round();
                      if (next != warmthStep) onWarmthChanged(next);
                    },
                  ),
                ),
              ),
            ),
            ReaderLightStepButton(
              key: const ValueKey('reader_warmth_up'),
              icon: QuarkIcons.add,
              tooltip: 'Warmer',
              size: buttonSize,
              onPressed: warmthStep < maxStep
                  ? () => onWarmthChanged(warmthStep + 1)
                  : null,
            ),
          ],
        ),
      ],
    );
  }
}

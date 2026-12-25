import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'quark_reader_light_control/reader_light_slider_row.dart';

/// The screen-light controls in an EPUB or PDF reader's settings panel (#4861,
/// #5482): an optional "Brightness" row on devices that support app-window
/// display brightness (iOS and Android) above a "Warmth" row on every
/// platform.
///
/// Each row pairs a plain-language heading and current level with a stepped
/// slider flanked by two large 56x56 dp step buttons. The Brightness row is
/// drawn only when [onBrightnessChanged] is non-null, so web and desktop
/// platforms omit it cleanly. While [isMatchingDevice] is true, the Brightness
/// row shows `"Device"`; once the reader picks a custom step, it shows the
/// percentage (from `5%` up to `100%`) alongside a **Match device** button
/// (when [onMatchDevice] is supplied) that hands control back to the OS.
///
/// It holds no state of its own. Buttons at the ends of either range are
/// disabled, and changes apply immediately without animation, honoring reduced
/// motion natively.
///
/// Key prefixes: `reader_brightness_auto`, `reader_brightness_down`,
/// `reader_brightness_slider`, `reader_brightness_up`, `reader_warmth_down`,
/// `reader_warmth_slider`, and `reader_warmth_up`.
///
/// ```dart
/// QuarkReaderLightControl(
///   warmthStep: settings.warmthStep,
///   warmthStepCount: ReaderConfig.warmthSteps.length,
///   onWarmthChanged: controller.setWarmthStep,
///   brightnessSteps: ReaderConfig.brightnessSteps,
///   brightnessStep: brightness.brightnessStep,
///   isMatchingDevice: brightness.isMatchingDevice,
///   onBrightnessChanged: brightness.isSupported
///       ? brightness.setBrightnessStep
///       : null,
///   onMatchDevice: brightness.matchDevice,
/// );
/// ```
class QuarkReaderLightControl extends StatelessWidget {
  /// Creates the light controls at [warmthStep] of [warmthStepCount], with an
  /// optional Brightness row when [onBrightnessChanged] is provided.
  const QuarkReaderLightControl({
    required this.warmthStep,
    required this.warmthStepCount,
    required this.onWarmthChanged,
    this.label = 'Warmth',
    this.brightnessSteps = defaultBrightnessSteps,
    this.brightnessStep = 5,
    this.isMatchingDevice = true,
    this.onBrightnessChanged,
    this.onMatchDevice,
    this.brightnessLabel = 'Brightness',
    super.key,
  }) : assert(
         warmthStepCount >= 2,
         'a warmth control needs at least two steps',
       ),
       assert(
         warmthStep >= 0 && warmthStep < warmthStepCount,
         'warmthStep must be in the table',
       ),
       assert(
         brightnessSteps.length >= 2,
         'a brightness control needs at least two steps',
       ),
       assert(
         brightnessStep >= 0 && brightnessStep < brightnessSteps.length,
         'brightnessStep must be in brightnessSteps',
       );

  /// Default 11 hardware brightness steps from `5%` (`0.05`, never pitch-black
  /// `0.0`) up to `100%` (`1.0`).
  static const List<double> defaultBrightnessSteps = [
    0.05,
    0.15,
    0.25,
    0.35,
    0.45,
    0.55,
    0.65,
    0.75,
    0.85,
    0.95,
    1.0,
  ];

  /// The square each Dimmer/Brighter and Cooler/Warmer button takes: larger
  /// than the 48dp minimum, matching `QuarkReaderTextSizeControl.buttonSize`.
  static const double buttonSize = 56;

  /// The current warmth step, from 0 (off) to `warmthStepCount - 1`.
  final int warmthStep;

  /// How many warmth steps there are, including step 0 (off).
  final int warmthStepCount;

  /// Called with the warmth step to move to.
  final ValueChanged<int> onWarmthChanged;

  /// The heading over the warmth control.
  final String label;

  /// Discrete hardware brightness fractions (`0.05` to `1.0`) stepped through
  /// by the Brightness buttons and slider.
  final List<double> brightnessSteps;

  /// The current index in [brightnessSteps] for the slider thumb.
  final int brightnessStep;

  /// Whether screen brightness currently follows the device rather than an
  /// active in-reader override.
  final bool isMatchingDevice;

  /// Called with the brightness step to move to; null hides the Brightness row
  /// on platforms without app-window brightness support (web and desktop).
  final ValueChanged<int>? onBrightnessChanged;

  /// Called when **Match device** is tapped to clear an active brightness
  /// override and restore system brightness.
  final VoidCallback? onMatchDevice;

  /// The heading over the brightness control.
  final String brightnessLabel;

  String _describeWarmthStep(int step) =>
      step == 0 ? 'Off' : '$step of ${warmthStepCount - 1}';

  int _percentForBrightnessStep(int step) =>
      (brightnessSteps[step] * 100).round();

  String _describeBrightnessStep(int step) {
    final percent = '${_percentForBrightnessStep(step)}%';
    return isMatchingDevice && step == brightnessStep
        ? 'Device ($percent)'
        : percent;
  }

  @override
  Widget build(BuildContext context) {
    final warmthRow = ReaderLightSliderRow(
      label: label,
      statusLabel: _describeWarmthStep(warmthStep),
      step: warmthStep,
      stepCount: warmthStepCount,
      buttonSize: buttonSize,
      downKey: const ValueKey('reader_warmth_down'),
      downIcon: QuarkIcons.remove,
      downTooltip: 'Cooler',
      sliderKey: const ValueKey('reader_warmth_slider'),
      upKey: const ValueKey('reader_warmth_up'),
      upIcon: QuarkIcons.add,
      upTooltip: 'Warmer',
      describeStep: _describeWarmthStep,
      onChanged: onWarmthChanged,
    );

    final onBrightness = onBrightnessChanged;
    if (onBrightness == null) return warmthRow;

    final tokens = QuarkTokens.of(context);
    final onMatch = onMatchDevice;
    final brightnessRow = ReaderLightSliderRow(
      label: brightnessLabel,
      statusLabel: isMatchingDevice
          ? 'Device'
          : '${_percentForBrightnessStep(brightnessStep)}%',
      trailingAction: !isMatchingDevice && onMatch != null
          ? OutlinedButton(
              key: const ValueKey('reader_brightness_auto'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, 48),
                padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
              ),
              onPressed: onMatch,
              child: const Text('Match device'),
            )
          : null,
      step: brightnessStep,
      stepCount: brightnessSteps.length,
      buttonSize: buttonSize,
      downKey: const ValueKey('reader_brightness_down'),
      downIcon: QuarkIcons.brightness_low,
      downTooltip: 'Dimmer screen',
      sliderKey: const ValueKey('reader_brightness_slider'),
      upKey: const ValueKey('reader_brightness_up'),
      upIcon: QuarkIcons.light_mode,
      upTooltip: 'Brighter screen',
      describeStep: _describeBrightnessStep,
      onChanged: onBrightness,
      emitSameStep: isMatchingDevice,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingMd,
      children: [brightnessRow, warmthRow],
    );
  }
}

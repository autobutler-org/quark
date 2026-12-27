import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/raw_develop_recipe.dart';
import '../theme/quark_tokens.dart';
import 'raw_develop_controls/raw_develop_slider.dart';

/// Plain-language camera RAW development controls (#4208): one-tap **Auto**,
/// **Reset**, and three sliders — **Brightness** (exposure in EV stops),
/// **Warmth** (white balance temperature), and **Bring back bright areas**
/// (highlight recovery) — plus a reassurance note that the original RAW file
/// is never modified.
///
/// The recipe belongs to the caller: [recipe] in, [onChanged] out with the
/// updated recipe whenever a slider moves or Reset is tapped. [onAuto] runs
/// automatic development (with [autoOn] highlighting the chip and
/// [autoLoading] showing a [QuarkLoader]). The widget lays out in a column
/// without scrolling; wrap it in a scroll container when height is bounded.
///
/// Key prefixes: `raw_develop_auto`, `raw_develop_reset`,
/// `raw_develop_slider_exposure`, `raw_develop_slider_warmth`,
/// `raw_develop_slider_highlights`, and `raw_develop_note`.
///
/// ```dart
/// RawDevelopControls(
///   recipe: controller.recipe,
///   autoOn: controller.isAutoOn,
///   autoLoading: controller.isAutoLoading,
///   onAuto: controller.toggleAuto,
///   onChanged: controller.setRecipe,
///   onChangeEnd: controller.endAdjusting,
/// );
/// ```
class RawDevelopControls extends StatelessWidget {
  /// Creates RAW development controls for [recipe].
  const RawDevelopControls({
    required this.recipe,
    required this.onChanged,
    this.onChangeEnd,
    this.autoOn = false,
    this.autoLoading = false,
    this.onAuto,
    this.note = defaultNote,
    super.key,
  });

  /// Default plain-language note reassuring the person that their RAW photo is
  /// never overwritten.
  static const String defaultNote = 'Your original RAW photo is never changed.';

  /// The current development recipe.
  final RawDevelopRecipe recipe;

  /// Called with the updated recipe as a slider moves or Reset is tapped.
  final ValueChanged<RawDevelopRecipe> onChanged;

  /// Called when a slider drag finishes, closing one history step.
  final VoidCallback? onChangeEnd;

  /// Whether Auto's computed values are currently active.
  final bool autoOn;

  /// Whether the Quark is currently computing Auto settings.
  final bool autoLoading;

  /// Toggles Auto development. Null disables the Auto chip.
  final VoidCallback? onAuto;

  /// Short note shown under the sliders; null or empty hides it.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final noteText = note;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Tooltip(
                message: autoOn
                    ? 'Put back the settings Auto replaced'
                    : 'Choose brightness, warmth, and highlights automatically',
                child: FilterChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: const ValueKey('raw_develop_auto'),
                  avatar: autoLoading
                      ? const QuarkLoader(size: 16)
                      : const Icon(QuarkIcons.auto_fix, size: 18),
                  label: const Text('Auto'),
                  selected: autoOn,
                  showCheckmark: false,
                  onSelected: onAuto == null || autoLoading
                      ? null
                      : (_) => onAuto!(),
                ),
              ),
              if (!recipe.isIdentity)
                TextButton(
                  key: const ValueKey('raw_develop_reset'),
                  onPressed: () => onChanged(const RawDevelopRecipe()),
                  child: const Text('Reset'),
                ),
            ],
          ),
          RawDevelopSlider(
            label: 'Brightness',
            valueText: RawDevelopRecipe.formatBrightness(recipe.exposure),
            value: recipe.exposure,
            min: RawDevelopRecipe.minExposure,
            max: RawDevelopRecipe.maxExposure,
            divisions: 80,
            sliderKey: const ValueKey('raw_develop_slider_exposure'),
            onChanged: (value) =>
                onChanged(recipe.copyWith(exposure: (value * 20).round() / 20)),
            onChangeEnd: onChangeEnd,
          ),
          RawDevelopSlider(
            label: 'Warmth',
            valueText: RawDevelopRecipe.formatWarmth(recipe.warmth),
            value: recipe.warmth,
            min: RawDevelopRecipe.minWarmth,
            max: RawDevelopRecipe.maxWarmth,
            divisions: 40,
            sliderKey: const ValueKey('raw_develop_slider_warmth'),
            onChanged: (value) =>
                onChanged(recipe.copyWith(warmth: (value * 20).round() / 20)),
            onChangeEnd: onChangeEnd,
          ),
          RawDevelopSlider(
            label: 'Bring back bright areas',
            valueText: RawDevelopRecipe.formatHighlights(recipe.highlights),
            value: recipe.highlights,
            min: RawDevelopRecipe.minHighlights,
            max: RawDevelopRecipe.maxHighlights,
            divisions: 20,
            sliderKey: const ValueKey('raw_develop_slider_highlights'),
            onChanged: (value) => onChanged(
              recipe.copyWith(highlights: (value * 20).round() / 20),
            ),
            onChangeEnd: onChangeEnd,
          ),
          if (noteText != null && noteText.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingXs),
              child: Text(
                noteText,
                key: const ValueKey('raw_develop_note'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

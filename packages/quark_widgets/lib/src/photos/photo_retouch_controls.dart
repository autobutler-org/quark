import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_segmented_choice.dart';
import '../models/photo_retouch.dart';
import '../theme/quark_tokens.dart';

/// The controls of the retouch editor (#4207): blur, pixelate or red eye, the
/// shape a drag draws, how strong the next region is, undo, redo, removing
/// the selected region, and the warning that goes with hiding something.
///
/// An effect with a [PhotoRetouchEffect.lockedShape] (red eye draws an
/// ellipse, #4512) shows that shape picked and the others disabled, and one
/// without [PhotoRetouchEffect.hasStrength] hides the strength slider.
///
/// The settings apply to the next region drawn. Every region is a step that
/// [onUndo] and [onRedo] walk, and [onRemoveSelected] takes the selected one
/// out as a step of its own. The warning says what a redaction needs: Save
/// keeps the unedited photo so the edit can be reverted, so the person shares
/// the edited photo and never "Download original".
///
/// The settings and the history are the caller's: values in, callbacks out.
/// A null [onUndo], [onRedo] or [onRemoveSelected] disables its button.
///
/// Key prefixes: `photo_retouch_effect_<blur|pixelate|redEye>` and
/// `photo_retouch_shape_<rectangle|ellipse|freehand>` on each choice's label,
/// `photo_retouch_strength`, `photo_retouch_undo`, `photo_retouch_redo`,
/// `photo_retouch_remove`, and `photo_retouch_warning`.
///
/// ```dart
/// PhotoRetouchControls(
///   effect: controller.effect,
///   shape: controller.shape,
///   strength: controller.strength,
///   onEffectChanged: controller.setEffect,
///   onShapeChanged: controller.setShape,
///   onStrengthChanged: controller.setStrength,
///   onUndo: controller.canUndo ? controller.undo : null,
///   onRedo: controller.canRedo ? controller.redo : null,
///   onRemoveSelected:
///       controller.selected == null ? null : controller.removeSelected,
/// );
/// ```
class PhotoRetouchControls extends StatelessWidget {
  /// Creates the controls.
  const PhotoRetouchControls({
    required this.effect,
    required this.shape,
    required this.strength,
    required this.onEffectChanged,
    required this.onShapeChanged,
    required this.onStrengthChanged,
    this.onUndo,
    this.onRedo,
    this.onRemoveSelected,
    super.key,
  });

  /// What the next region does.
  final PhotoRetouchEffect effect;

  /// The shape a drag draws, unless [effect] locks it.
  final PhotoRetouchShape shape;

  /// The next region's strength, 0 to 1.
  final double strength;

  /// Called with the effect picked.
  final ValueChanged<PhotoRetouchEffect> onEffectChanged;

  /// Called with the shape picked.
  final ValueChanged<PhotoRetouchShape> onShapeChanged;

  /// Called with the strength as the slider moves.
  final ValueChanged<double> onStrengthChanged;

  /// Takes back the last step. Null disables Undo.
  final VoidCallback? onUndo;

  /// Puts back the step last undone. Null disables Redo.
  final VoidCallback? onRedo;

  /// Removes the selected region. Null disables Remove.
  final VoidCallback? onRemoveSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final muted = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: tokens.mutedForeground);
    final gap = SizedBox(height: tokens.spacingMd);
    final locked = effect.lockedShape;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.spacingLg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              QuarkSegmentedChoice<PhotoRetouchEffect>(
                segments: [
                  for (final e in PhotoRetouchEffect.values)
                    ButtonSegment(
                      value: e,
                      label: Text(
                        e.label,
                        key: ValueKey('photo_retouch_effect_${e.name}'),
                      ),
                    ),
                ],
                selected: effect,
                onChanged: onEffectChanged,
              ),
              gap,
              QuarkSegmentedChoice<PhotoRetouchShape>(
                segments: [
                  for (final s in PhotoRetouchShape.values)
                    ButtonSegment(
                      value: s,
                      enabled: locked == null || s == locked,
                      label: Text(
                        s.label,
                        key: ValueKey('photo_retouch_shape_${s.name}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                selected: locked ?? shape,
                onChanged: onShapeChanged,
              ),
              gap,
              if (effect.hasStrength)
                Row(
                  children: [
                    Text(
                      'Strength',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    Expanded(
                      child: Slider(
                        key: const ValueKey('photo_retouch_strength'),
                        value: strength,
                        onChanged: onStrengthChanged,
                      ),
                    ),
                  ],
                ),
              Text(
                effect == PhotoRetouchEffect.redEye
                    ? 'Drag a circle around each red eye. Tap a circle to '
                          'pick it.'
                    : 'Drag on the photo to draw an area to hide. Tap an '
                          'area to pick it.',
                key: const ValueKey('photo_retouch_hint'),
                style: muted,
              ),
              Wrap(
                spacing: tokens.spacingSm,
                children: [
                  TextButton.icon(
                    key: const ValueKey('photo_retouch_undo'),
                    onPressed: onUndo,
                    icon: const Icon(QuarkIcons.undo),
                    label: const Text('Undo'),
                  ),
                  TextButton.icon(
                    key: const ValueKey('photo_retouch_redo'),
                    onPressed: onRedo,
                    icon: const Icon(QuarkIcons.redo),
                    label: const Text('Redo'),
                  ),
                  TextButton.icon(
                    key: const ValueKey('photo_retouch_remove'),
                    onPressed: onRemoveSelected,
                    icon: const Icon(QuarkIcons.delete_outline),
                    label: const Text('Remove area'),
                  ),
                ],
              ),
              gap,
              Text(
                'Save keeps the unedited photo so you can revert it later. '
                'When you share this photo, share it as it looks here. Never '
                'share it with "Download original", which gives back what '
                'you hid.',
                key: const ValueKey('photo_retouch_warning'),
                style: muted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

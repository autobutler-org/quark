import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_segmented_choice.dart';
import '../layout/quark_bar_icon_button.dart';
import '../models/photo_retouch.dart';
import '../theme/quark_tokens.dart';
import 'photo_edit_panel/photo_edit_panel_footer.dart';
import 'photo_edit_panel/photo_edit_slider_row.dart';

/// The controls of the retouch editor (#4207): blur, pixelate, red eye,
/// clone or heal, the shape a drag draws, how strong the next region is, the
/// brush, undo, redo, removing the selected region, and the warning that
/// goes with hiding something.
///
/// The effects are the one row of tabs (#5492). Under it sits only what the
/// picked effect can change, each setting on a line of its own with its
/// name in front. Blur and pixelate have the shape a drag draws and a
/// strength. An effect with a
/// [PhotoRetouchEffect.lockedShape] has no shape to choose, so it shows no
/// shapes: red eye always draws an ellipse (#4512) and has no strength
/// either. Clone (#4513) paints a stroke instead of outlining an area, so it
/// has [onPickSource], which asks for a tap on the place to copy from, and
/// the [brush]'s size, hardness and opacity. Heal (#4514) paints with the
/// same brush but finds its own source, so it has no [onPickSource] button.
/// The closing row has the hint on the left and Undo, Redo and Remove on
/// the right, in the same corner whatever effect is picked.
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
/// Key prefixes: `photo_retouch_effect_<blur|pixelate|redEye|clone|heal>` and
/// `photo_retouch_shape_<rectangle|ellipse|freehand>` on each choice's label,
/// `photo_retouch_strength`, `photo_retouch_pick_source`,
/// `photo_retouch_brush_<size|hardness|opacity>`, `photo_retouch_hint`,
/// `photo_retouch_undo`, `photo_retouch_redo`, `photo_retouch_remove`, and
/// `photo_retouch_warning`.
///
/// ```dart
/// PhotoRetouchControls(
///   effect: controller.effect,
///   shape: controller.shape,
///   strength: controller.strength,
///   onEffectChanged: controller.setEffect,
///   onShapeChanged: controller.setShape,
///   onStrengthChanged: controller.setStrength,
///   brush: controller.brush,
///   onBrushChanged: controller.setBrush,
///   pickingSource: controller.isPickingSource,
///   onPickSource: controller.pickSource,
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
    this.brush = const PhotoRetouchBrush(),
    this.onBrushChanged,
    this.pickingSource = false,
    this.onPickSource,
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

  /// The brush the next clone stroke paints with.
  final PhotoRetouchBrush brush;

  /// Called with the brush as one of its sliders moves. Null disables them.
  final ValueChanged<PhotoRetouchBrush>? onBrushChanged;

  /// Whether the next tap on the photo picks the place a clone copies from,
  /// which the hint then asks for.
  final bool pickingSource;

  /// Asks for a tap on the place to copy from. Null disables the button.
  final VoidCallback? onPickSource;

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
    ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground);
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
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                selected: effect,
                onChanged: onEffectChanged,
              ),
              SizedBox(height: tokens.spacingXs),
              if (effect.lockedShape == null)
                Row(
                  children: [
                    SizedBox(
                      width: PhotoEditSliderRow.labelWidth,
                      child: Text(
                        'Shape',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                    Expanded(
                      child: QuarkSegmentedChoice<PhotoRetouchShape>(
                        segments: [
                          for (final s in PhotoRetouchShape.values)
                            if (s.isOutline)
                              ButtonSegment(
                                value: s,
                                label: Text(
                                  s.label,
                                  key: ValueKey(
                                    'photo_retouch_shape_${s.name}',
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                        ],
                        selected: shape,
                        onChanged: onShapeChanged,
                      ),
                    ),
                  ],
                ),
              if (effect.picksSource)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton.icon(
                    key: const ValueKey('photo_retouch_pick_source'),
                    onPressed: onPickSource,
                    icon: const Icon(QuarkIcons.location_on_outlined, size: 18),
                    label: const Text('Pick source'),
                  ),
                ),
              if (effect.hasBrush)
                for (final (key, label, value, min, max, changed) in [
                  (
                    'size',
                    'Size',
                    brush.size,
                    PhotoRetouchBrush.minSize,
                    PhotoRetouchBrush.maxSize,
                    (double v) => brush.copyWith(size: v),
                  ),
                  (
                    'hardness',
                    'Hardness',
                    brush.hardness,
                    0.0,
                    1.0,
                    (double v) => brush.copyWith(hardness: v),
                  ),
                  (
                    'opacity',
                    'Opacity',
                    brush.opacity,
                    0.0,
                    1.0,
                    (double v) => brush.copyWith(opacity: v),
                  ),
                ])
                  PhotoEditSliderRow(
                    label: label,
                    sliderKey: ValueKey('photo_retouch_brush_$key'),
                    value: value,
                    min: min,
                    max: max,
                    onChanged: onBrushChanged == null
                        ? null
                        : (v) => onBrushChanged!(changed(v)),
                  ),
              if (effect.hasStrength)
                PhotoEditSliderRow(
                  label: 'Strength',
                  sliderKey: const ValueKey('photo_retouch_strength'),
                  value: strength,
                  onChanged: onStrengthChanged,
                ),
              SizedBox(height: tokens.spacingXs),
              PhotoEditPanelFooter(
                message: switch (effect) {
                  PhotoRetouchEffect.clone when pickingSource =>
                    'Tap the photo where to copy from.',
                  PhotoRetouchEffect.clone =>
                    'Paint over what to cover. Tap a stroke, then drag '
                        'its ring to copy from elsewhere.',
                  PhotoRetouchEffect.heal =>
                    'Brush over a spot to heal it. Tap a heal, then drag '
                        'its ring to move the patch.',
                  PhotoRetouchEffect.redEye =>
                    'Drag a circle around each red eye. Tap a circle to '
                        'pick it.',
                  PhotoRetouchEffect.blur || PhotoRetouchEffect.pixelate =>
                    'Drag to draw an area to hide. Tap an area to pick it.',
                },
                messageKey: const ValueKey('photo_retouch_hint'),
                actions: [
                  QuarkBarIconButton(
                    key: const ValueKey('photo_retouch_undo'),
                    icon: QuarkIcons.undo,
                    tooltip: 'Undo',
                    onPressed: onUndo,
                  ),
                  QuarkBarIconButton(
                    key: const ValueKey('photo_retouch_redo'),
                    icon: QuarkIcons.redo,
                    tooltip: 'Redo',
                    onPressed: onRedo,
                  ),
                  QuarkBarIconButton(
                    key: const ValueKey('photo_retouch_remove'),
                    icon: QuarkIcons.delete_outline,
                    tooltip: 'Remove',
                    onPressed: onRemoveSelected,
                  ),
                ],
              ),
              Padding(
                padding: EdgeInsets.only(
                  top: tokens.spacingSm,
                  bottom: tokens.spacingXs,
                ),
                child: Text(
                  'Save keeps the original. To share, send the photo as it '
                  'looks here: "Download original" gives back what you hid.',
                  key: const ValueKey('photo_retouch_warning'),
                  style: muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

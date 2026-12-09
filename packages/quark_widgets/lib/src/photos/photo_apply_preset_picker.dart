import 'package:material_ui/material_ui.dart';

import '../models/photo_preset.dart';
import '../theme/quark_tokens.dart';

/// The body of **Apply preset** on a selection of photos (#4205): the
/// presets to pick one from, and how to save, **Save over photos** with
/// each original kept so every photo can be reverted on its own, or **Save
/// as copies**.
///
/// The choice is the caller's: [selectedId] and [asCopies] in,
/// [onSelected] and [onAsCopiesChanged] out. [onApply] is null until a
/// preset is chosen. With no presets, it says how to make one.
///
/// Key prefixes: `photo_apply_preset_<id>` on each preset,
/// `photo_apply_preset_over` and `photo_apply_preset_copies` on the two
/// ways to save, and `photo_apply_preset_cancel` and
/// `photo_apply_preset_apply`.
///
/// ```dart
/// PhotoApplyPresetPicker(
///   photoCount: 12,
///   presets: presets,
///   selectedId: chosen,
///   asCopies: asCopies,
///   onSelected: (id) => setState(() => chosen = id),
///   onAsCopiesChanged: (value) => setState(() => asCopies = value),
///   onCancel: () => Navigator.pop(context),
///   onApply: chosen == null ? null : () => Navigator.pop(context, chosen),
/// );
/// ```
class PhotoApplyPresetPicker extends StatelessWidget {
  /// Creates the picker for [photoCount] photos.
  const PhotoApplyPresetPicker({
    required this.photoCount,
    required this.presets,
    required this.selectedId,
    required this.asCopies,
    required this.onSelected,
    required this.onAsCopiesChanged,
    required this.onCancel,
    required this.onApply,
    super.key,
  });

  /// How many photos the preset goes on, for the title.
  final int photoCount;

  /// The account's presets.
  final List<PhotoPreset> presets;

  /// The id of the preset chosen, or null.
  final String? selectedId;

  /// Whether each edit is saved as a new photo rather than over the photo.
  final bool asCopies;

  /// Called with the id of the preset tapped.
  final ValueChanged<String> onSelected;

  /// Called with true for Save as copies and false for Save over photos.
  final ValueChanged<bool> onAsCopiesChanged;

  /// Closes without applying anything.
  final VoidCallback onCancel;

  /// Applies the chosen preset. Null disables it.
  final VoidCallback? onApply;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final photos = photoCount == 1 ? '1 photo' : '$photoCount photos';
    return AlertDialog(
      title: Text('Apply a preset to $photos'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: RadioGroup<String>(
            groupValue: selectedId,
            onChanged: (id) {
              if (id != null) onSelected(id);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (presets.isEmpty)
                  Text(
                    'You have no presets yet. Open a photo, adjust it, and '
                    'choose Save as preset.',
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                for (final preset in presets)
                  RadioListTile<String>(
                    key: ValueKey('photo_apply_preset_${preset.id}'),
                    contentPadding: EdgeInsets.zero,
                    value: preset.id,
                    title: Text(preset.name, overflow: TextOverflow.ellipsis),
                  ),
                SizedBox(height: tokens.spacingSm),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: false,
                      label: Text(
                        'Save over photos',
                        key: ValueKey('photo_apply_preset_over'),
                      ),
                    ),
                    ButtonSegment(
                      value: true,
                      label: Text(
                        'Save as copies',
                        key: ValueKey('photo_apply_preset_copies'),
                      ),
                    ),
                  ],
                  selected: {asCopies},
                  showSelectedIcon: false,
                  onSelectionChanged: (value) =>
                      onAsCopiesChanged(value.single),
                ),
                SizedBox(height: tokens.spacingXs),
                Text(
                  asCopies
                      ? 'Each edit is saved as a new photo beside its own.'
                      : 'Each original is kept, so every photo can be '
                            'reverted on its own.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('photo_apply_preset_cancel'),
          onPressed: onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('photo_apply_preset_apply'),
          onPressed: onApply,
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

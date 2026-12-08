import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/photo_preset.dart';
import '../theme/quark_tokens.dart';

/// The photo editor's saved presets (#4205): **Save as preset**, then one
/// row per preset. Tapping a preset applies it, and the sliders can move on
/// from there; each row's menu renames or deletes it.
///
/// The presets, and whether they are loading or failed to, are the
/// caller's. A null [onSave] disables Save as preset, for an edit with
/// nothing set. The widget lays its rows out in a column and does not
/// scroll.
///
/// Key prefixes: `photo_preset_save`, `photo_preset_<id>` on each row,
/// `photo_preset_menu_<id>` on its menu, and `photo_preset_rename_<id>` and
/// `photo_preset_delete_<id>` on the menu's items.
///
/// ```dart
/// PhotoPresetList(
///   presets: controller.presets,
///   isLoading: controller.presetsLoading,
///   onSave: controller.hasChanges ? savePreset : null,
///   onApply: controller.applyPreset,
///   onRename: renamePreset,
///   onDelete: deletePreset,
/// );
/// ```
class PhotoPresetList extends StatelessWidget {
  /// Creates the list of [presets].
  const PhotoPresetList({
    required this.presets,
    required this.onSave,
    required this.onApply,
    required this.onRename,
    required this.onDelete,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The account's presets, oldest first.
  final List<PhotoPreset> presets;

  /// Whether the presets are still loading.
  final bool isLoading;

  /// Why the presets could not load, shown in place of the rows, or null.
  final String? error;

  /// Saves the edit as it stands as a new preset. Null disables it.
  final VoidCallback? onSave;

  /// Applies a preset.
  final ValueChanged<PhotoPreset> onApply;

  /// Asks for a preset's new name.
  final ValueChanged<PhotoPreset> onRename;

  /// Deletes a preset.
  final ValueChanged<PhotoPreset> onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final error = this.error;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Row(
              children: [
                Expanded(
                  child: Text('Presets', style: theme.textTheme.titleSmall),
                ),
                TextButton.icon(
                  key: const ValueKey('photo_preset_save'),
                  onPressed: onSave,
                  icon: const Icon(QuarkIcons.add, size: 18),
                  label: const Text('Save as preset'),
                ),
              ],
            ),
          ),
          if (isLoading && presets.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
              child: const Center(child: QuarkLoader(size: 20)),
            )
          else if (error != null)
            Text(error, style: TextStyle(color: theme.colorScheme.error))
          else if (presets.isEmpty)
            Text(
              'Save the sliders as a preset to use them on other photos.',
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            )
          else
            for (final preset in presets)
              ListTile(
                key: ValueKey('photo_preset_${preset.id}'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(preset.name, overflow: TextOverflow.ellipsis),
                onTap: () => onApply(preset),
                trailing: PopupMenuButton<bool>(
                  key: ValueKey('photo_preset_menu_${preset.id}'),
                  tooltip: 'Preset options',
                  icon: const Icon(QuarkIcons.more_vert, size: 18),
                  onSelected: (rename) =>
                      rename ? onRename(preset) : onDelete(preset),
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      key: ValueKey('photo_preset_rename_${preset.id}'),
                      value: true,
                      child: const Text('Rename'),
                    ),
                    PopupMenuItem(
                      key: ValueKey('photo_preset_delete_${preset.id}'),
                      value: false,
                      child: const Text('Delete'),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

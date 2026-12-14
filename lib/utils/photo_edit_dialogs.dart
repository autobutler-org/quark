import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/photo_edit_config.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks "Discard your changes?" before a photo edit with unsaved changes is
/// canceled (#4163); true only when the user chose to discard them.
///
/// Every editing tool asks this the same way, so leaving an edit reads the
/// same in each. An edit with nothing changed closes without asking. The
/// buttons are keyed `photo_edit_discard_cancel` and
/// `photo_edit_discard_confirm`.
Future<bool> confirmDiscardPhotoEdit(BuildContext context) =>
    confirmDestructive(
      context,
      title: 'Discard your changes?',
      body: 'The photo stays as it was before you started editing.',
      keyPrefix: 'photo_edit_discard',
      confirmLabel: 'Discard',
    );

/// Asks for a photo edit preset's name (#4205), filled with [initialName]
/// when renaming. Returns the trimmed name, or null when canceled.
Future<String?> promptForPresetName(
  BuildContext context, {
  String initialName = '',
}) async {
  final renaming = initialName.isNotEmpty;
  final name = await QuarkWidget.showDialog<String>(
    context,
    useRootNavigator: true,
    builder: (dialogContext) => QuarkNameDialog(
      title: renaming ? 'Rename preset' : 'Save as preset',
      label: 'Preset name',
      submitLabel: renaming ? 'Rename' : 'Save',
      initialName: initialName,
      validator: (name) => name.trim().isEmpty
          ? Errors.nameBlank
          : name.trim().runes.length > PhotoEditConfig.maxPresetNameLength
          ? Errors.nameTooLong
          : null,
      onSubmit: (name) => Navigator.of(dialogContext).pop(name),
      onCancel: () => Navigator.of(dialogContext).pop(),
    ),
  );
  return name?.trim();
}

/// Asks before a preset is deleted; true only when the user chose to.
Future<bool> confirmDeletePreset(BuildContext context, PhotoPreset preset) =>
    confirmDestructive(
      context,
      title: 'Delete "${preset.name}"?',
      body: 'Photos you applied it to keep their edits.',
      keyPrefix: 'photo_preset_delete_confirm',
    );

/// Asks which of [presets] to apply to [photoCount] selected photos, and
/// whether to save over them or as copies (#4205). Null when canceled.
Future<({PhotoPreset preset, bool asCopies})?> pickPresetToApply(
  BuildContext context, {
  required int photoCount,
  required List<PhotoPreset> presets,
}) {
  String? chosen = presets.length == 1 ? presets.single.id : null;
  var asCopies = false;
  return QuarkWidget.showDialog<({PhotoPreset preset, bool asCopies})>(
    context,
    useRootNavigator: true,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => PhotoApplyPresetPicker(
        photoCount: photoCount,
        presets: presets,
        selectedId: chosen,
        asCopies: asCopies,
        onSelected: (id) => setState(() => chosen = id),
        onAsCopiesChanged: (value) => setState(() => asCopies = value),
        onCancel: () => Navigator.of(dialogContext).pop(),
        onApply: chosen == null
            ? null
            : () => Navigator.of(dialogContext).pop((
                preset: presets.firstWhere((p) => p.id == chosen),
                asCopies: asCopies,
              )),
      ),
    ),
  );
}

/// Asks before the copied edits are pasted onto [photoCount] selected photos,
/// and whether to save over them or as copies (#4197): true for copies,
/// false for over the photos, null when canceled.
Future<bool?> confirmPasteEdits(
  BuildContext context, {
  required int photoCount,
}) {
  var asCopies = false;
  return QuarkWidget.showDialog<bool>(
    context,
    useRootNavigator: true,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => PhotoPasteEditsDialog(
        photoCount: photoCount,
        asCopies: asCopies,
        onAsCopiesChanged: (value) => setState(() => asCopies = value),
        onCancel: () => Navigator.of(dialogContext).pop(),
        onPaste: () => Navigator.of(dialogContext).pop(asCopies),
      ),
    ),
  );
}

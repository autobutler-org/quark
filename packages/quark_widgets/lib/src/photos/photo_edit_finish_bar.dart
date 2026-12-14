import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';

/// The row that finishes a photo edit: Cancel, Save as copy and Save (#4163).
///
/// Every editing tool ends on this one choice. **Save** applies the edit to
/// the photo itself, which keeps its place in every album, and its original
/// stays restorable. **Save as copy** writes the edit as a new photo and
/// leaves this one as it was. The caller does the saving and, when
/// [onCancel] runs with [hasChanges] set, asks before discarding them.
///
/// Both saves are disabled until [hasChanges], since there is nothing to
/// save, and every button is disabled while [isSaving], which also shows a
/// [QuarkLoader] beside them. A null [onSave] leaves Save out, for a photo
/// that cannot be saved over: one the account may only read, or one in a
/// format an edit cannot be written back in. A null [onSaveCopy] disables
/// Save as copy, for an edit whose copy would hold nothing new: a markup
/// whose every mark was erased, which Save turns back into the original.
///
/// Key prefixes: `photo_edit_cancel`, `photo_edit_save_copy`,
/// `photo_edit_save`.
///
/// ```dart
/// PhotoEditFinishBar(
///   hasChanges: controller.hasChanges,
///   isSaving: controller.isSaving,
///   onCancel: cancel,
///   onSaveCopy: controller.saveCopy,
///   onSave: controller.save,
/// );
/// ```
class PhotoEditFinishBar extends StatelessWidget {
  /// Creates the row.
  const PhotoEditFinishBar({
    required this.hasChanges,
    required this.onCancel,
    required this.onSaveCopy,
    this.onSave,
    this.isSaving = false,
    super.key,
  });

  /// Whether the edit differs from the photo, which enables both saves.
  final bool hasChanges;

  /// Whether a save is running, which disables every button.
  final bool isSaving;

  /// Leaves the editor. The caller confirms first when [hasChanges].
  final VoidCallback onCancel;

  /// Saves the edit as a new photo and leaves this one unchanged. Null
  /// disables the button.
  final VoidCallback? onSaveCopy;

  /// Saves the edit over this photo. Null leaves the button out.
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final canSave = hasChanges && !isSaving;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            TextButton(
              key: const ValueKey('photo_edit_cancel'),
              onPressed: isSaving ? null : onCancel,
              child: const Text('Cancel'),
            ),
            if (isSaving) ...[
              const SizedBox(width: 8),
              const QuarkLoader(size: 20),
            ],
            // Save as copy takes the room that is left, so it gives up
            // letters before the row overflows a narrow phone (#1599).
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: OutlinedButton(
                  key: const ValueKey('photo_edit_save_copy'),
                  onPressed: canSave ? onSaveCopy : null,
                  child: const Text(
                    'Save as copy',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            if (onSave case final onSave?) ...[
              const SizedBox(width: 8),
              FilledButton(
                key: const ValueKey('photo_edit_save'),
                onPressed: canSave ? onSave : null,
                child: const Text('Save'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import 'photo_save_mode_choice.dart';

/// The body of **Paste edits** on a selection of photos (#4197): what is
/// pasted, the adjustments Copy edits copied in the editor, and how to save,
/// **Save over photos** with each original kept so every photo can be
/// reverted on its own, or **Save as copies**.
///
/// The choice is the caller's: [asCopies] in, [onAsCopiesChanged] out.
///
/// Key prefixes: `photo_paste_edits_over` and `photo_paste_edits_copies` on
/// the two ways to save, and `photo_paste_edits_cancel` and
/// `photo_paste_edits_paste`.
///
/// ```dart
/// PhotoPasteEditsDialog(
///   photoCount: 12,
///   asCopies: asCopies,
///   onAsCopiesChanged: (value) => setState(() => asCopies = value),
///   onCancel: () => Navigator.pop(context),
///   onPaste: () => Navigator.pop(context, asCopies),
/// );
/// ```
class PhotoPasteEditsDialog extends StatelessWidget {
  /// Creates the dialog for [photoCount] photos.
  const PhotoPasteEditsDialog({
    required this.photoCount,
    required this.asCopies,
    required this.onAsCopiesChanged,
    required this.onCancel,
    required this.onPaste,
    super.key,
  });

  /// How many photos the edits go on, for the title.
  final int photoCount;

  /// Whether each edit is saved as a new photo rather than over the photo.
  final bool asCopies;

  /// Called with true for Save as copies and false for Save over photos.
  final ValueChanged<bool> onAsCopiesChanged;

  /// Closes without pasting anything.
  final VoidCallback onCancel;

  /// Pastes the edits.
  final VoidCallback onPaste;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final photos = photoCount == 1 ? '1 photo' : '$photoCount photos';
    return AlertDialog(
      title: Text('Paste edits onto $photos'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'The light, color, levels and curves you copied. Crop and '
                'markup are not pasted.',
              ),
              SizedBox(height: tokens.spacingMd),
              PhotoSaveModeChoice(
                asCopies: asCopies,
                onChanged: onAsCopiesChanged,
                keyPrefix: 'photo_paste_edits',
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('photo_paste_edits_cancel'),
          onPressed: onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('photo_paste_edits_paste'),
          onPressed: onPaste,
          child: const Text('Paste'),
        ),
      ],
    );
  }
}

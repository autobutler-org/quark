import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The row that ends the key photo picker (#4159): Cancel, Reset to
/// original, and Make key photo.
///
/// **Make key photo** is disabled while the handle is on the current key
/// photo, since there is nothing to change. **Reset to original** shows only
/// for a photo with a key photo, through [onReset]. Every button is disabled
/// while [isSaving], which shows a [QuarkLoader] in Make key photo's place.
///
/// Keys: `live_key_photo_cancel`, `live_key_photo_reset`,
/// `live_key_photo_make`.
class KeyPhotoFinishBar extends StatelessWidget {
  /// Whether the handle is on a frame that can become the key photo.
  final bool canSave;

  /// Whether a save or reset is running.
  final bool isSaving;

  /// Leaves the picker. The caller asks first when the handle moved.
  final VoidCallback onCancel;

  /// Puts the camera's still back. Null leaves the button out.
  final VoidCallback? onReset;

  /// Makes the frame under the handle the key photo.
  final VoidCallback onSave;

  const KeyPhotoFinishBar({
    super.key,
    required this.canSave,
    required this.isSaving,
    required this.onCancel,
    required this.onSave,
    this.onReset,
  });

  @override
  Widget build(BuildContext context) {
    final onReset = this.onReset;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            TextButton(
              key: const ValueKey('live_key_photo_cancel'),
              onPressed: isSaving ? null : onCancel,
              child: const Text('Cancel'),
            ),
            // The two actions share the room that is left and give up
            // letters before the row overflows a narrow phone (#1599).
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (onReset != null) ...[
                    Flexible(
                      child: OutlinedButton(
                        key: const ValueKey('live_key_photo_reset'),
                        onPressed: isSaving ? null : onReset,
                        child: const Text(
                          'Reset to original',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    child: FilledButton(
                      key: const ValueKey('live_key_photo_make'),
                      onPressed: canSave && !isSaving ? onSave : null,
                      child: isSaving
                          ? const QuarkLoader(size: 20)
                          : const Text(
                              'Make key photo',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

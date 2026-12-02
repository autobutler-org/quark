import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';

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

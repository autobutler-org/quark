import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// Export action footer pinned at the bottom of `QuarkBookNotebook`: Copy all
/// and Save as a file (#4871).
class BookNotebookExportBar extends StatelessWidget {
  /// Creates the export footer.
  const BookNotebookExportBar({
    required this.enabled,
    required this.isSaving,
    this.onCopyAll,
    this.onSaveToFile,
    super.key,
  });

  /// Whether export actions are available (true when marks are loaded and
  /// non-empty).
  final bool enabled;

  /// Whether saving to a file is currently in progress.
  final bool isSaving;

  /// Called when Copy all is tapped; null omits the button.
  final VoidCallback? onCopyAll;

  /// Called when Save as a file is tapped; null omits the button.
  final VoidCallback? onSaveToFile;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final copyAll = onCopyAll;
    final saveToFile = onSaveToFile;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        0,
        tokens.spacingMd,
        tokens.spacingSm,
      ),
      child: Wrap(
        spacing: tokens.spacingSm,
        runSpacing: tokens.spacingXs,
        alignment: WrapAlignment.start,
        children: [
          if (copyAll != null)
            OutlinedButton.icon(
              key: const ValueKey('book_notebook_copy_all'),
              onPressed: enabled ? copyAll : null,
              icon: const Icon(QuarkIcons.content_copy, size: 18),
              label: const Text('Copy all'),
            ),
          if (saveToFile != null)
            FilledButton.icon(
              key: const ValueKey('book_notebook_save_file'),
              onPressed: enabled && !isSaving ? saveToFile : null,
              icon: isSaving
                  ? const QuarkLoader(size: 16)
                  : const Icon(QuarkIcons.save, size: 18),
              label: const Text('Save as a file'),
            ),
        ],
      ),
    );
  }
}

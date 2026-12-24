import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/list_date_label.dart';

/// Offers the unsaved edits this device kept for a document that was just
/// opened (#5390). Pops true to restore them and false to discard them. Back
/// does not close it: typing on would replace the edits without an answer.
///
/// Keys: `document_draft_discard` and `document_draft_restore`.
class DocumentDraftDialog extends StatelessWidget {
  /// The document's name, without its extension.
  final String name;

  /// When the edits were last kept.
  final DateTime writtenAt;

  const DocumentDraftDialog({
    required this.name,
    required this.writtenAt,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final time = TimeOfDay.fromDateTime(writtenAt.toLocal()).format(context);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        title: const Text('Restore unsaved edits?'),
        content: Text(
          'This device has edits to "$name" that were not saved to your '
          'Quark. They are from ${listDateLabel(writtenAt)} at $time.\n\n'
          'Restore them to carry on, or discard them for good.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('document_draft_discard'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Discard'),
          ),
          FilledButton(
            key: const ValueKey('document_draft_restore'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
  }
}

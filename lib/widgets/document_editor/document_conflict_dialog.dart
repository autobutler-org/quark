import 'package:material_ui/material_ui.dart';

/// What the user chose for edits whose document changed or went away on the
/// Quark after it was opened.
enum DocumentConflictChoice {
  /// Save the edits as a new file and go on there.
  keepMine,

  /// Drop the edits and show the copy on the Quark.
  useNewer,
}

/// Asks what to do with edits a save would have put over a newer copy of the
/// document, or whose document was deleted or moved (#5391). Nothing on the
/// Quark is replaced whatever the answer. Pops with a
/// [DocumentConflictChoice], or null to decide later.
///
/// Keys: `document_conflict_later`, `document_conflict_newer` and
/// `document_conflict_mine`.
class DocumentConflictDialog extends StatelessWidget {
  /// The document's name, without its extension.
  final String name;

  /// Whether the document is gone rather than changed.
  final bool missing;

  const DocumentConflictDialog({
    required this.name,
    required this.missing,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    void choose([DocumentConflictChoice? choice]) =>
        Navigator.of(context).pop(choice);

    return AlertDialog(
      scrollable: true,
      title: Text(
        missing
            ? 'This document was deleted or moved'
            : 'This document changed elsewhere',
      ),
      content: Text(
        missing
            ? '"$name" is no longer where you opened it. Your edits are not '
                  'saved.\n\n'
                  'You can save them as a new file in the same folder.'
            : '"$name" changed on your Quark after you opened it, so your '
                  'edits are not saved. Nothing has been replaced.\n\n'
                  'Keep your version as a separate copy, or use the newer '
                  'version and lose your edits.',
      ),
      actions: [
        TextButton(
          key: const ValueKey('document_conflict_later'),
          onPressed: choose,
          child: const Text('Decide later'),
        ),
        if (!missing)
          TextButton(
            key: const ValueKey('document_conflict_newer'),
            onPressed: () => choose(DocumentConflictChoice.useNewer),
            child: const Text('Use newer version'),
          ),
        FilledButton(
          key: const ValueKey('document_conflict_mine'),
          onPressed: () => choose(DocumentConflictChoice.keepMine),
          child: Text(missing ? 'Save as new file' : 'Keep mine as a copy'),
        ),
      ],
    );
  }
}

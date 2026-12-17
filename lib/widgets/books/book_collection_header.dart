import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The row above a book collection's books (#4895): how many it holds, and
/// buttons to rename and delete it, in words, so neither hides behind a
/// menu. On a phone the buttons wrap under the count.
///
/// Key prefixes: `book_collection_rename` and `book_collection_delete`.
class BookCollectionHeader extends StatelessWidget {
  /// The header for [collection].
  const BookCollectionHeader({
    required this.collection,
    required this.onRename,
    required this.onDelete,
    super.key,
  });

  /// The collection whose count it shows.
  final BookCollectionItem collection;

  /// Called by **Rename**.
  final VoidCallback onRename;

  /// Called by **Delete collection**.
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingSm,
        tokens.spacingMd,
        0,
      ),
      child: Wrap(
        spacing: tokens.spacingSm,
        runSpacing: tokens.spacingSm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Padding(
            padding: EdgeInsets.only(right: tokens.spacingSm),
            child: Text(
              collection.countLabel,
              style: TextStyle(color: tokens.mutedForeground),
            ),
          ),
          OutlinedButton.icon(
            key: const ValueKey('book_collection_rename'),
            onPressed: onRename,
            icon: const Icon(QuarkIcons.edit_outlined),
            label: const Text('Rename'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('book_collection_delete'),
            onPressed: onDelete,
            icon: const Icon(QuarkIcons.delete_outline),
            label: const Text('Delete collection'),
          ),
        ],
      ),
    );
  }
}

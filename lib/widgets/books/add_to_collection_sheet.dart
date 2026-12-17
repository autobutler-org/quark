import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_collections_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/books/book_collection_name_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The **Add to collection** sheet (#4895): the package's
/// [QuarkBookCollectionSheet] over a [BookCollectionsController], for one
/// book from its menu or the library's selection.
///
/// A tap on a collection puts the books in it, or takes them out when it is
/// checked; **New collection** asks for a name and makes one holding them.
/// A change the Quark refuses is said in a message, and the check stays as
/// it was.
class AddToCollectionSheet extends StatelessWidget {
  /// The sheet over [controller], whose [BookCollectionsController.adding]
  /// are the books.
  const AddToCollectionSheet({required this.controller, super.key});

  /// Opens the sheet on [books] and waits for it to close.
  static Future<void> show(
    BuildContext context,
    BookCollectionsController controller,
    List<Book> books,
  ) async {
    if (books.isEmpty) return;
    controller.startAdding(books);
    await showQuarkSheet<void>(
      context,
      title: books.length == 1
          ? 'Add "${books.single.displayTitle}" to a collection'
          : 'Add ${books.length} books to a collection',
      builder: (_) => AddToCollectionSheet(controller: controller),
    );
    controller.stopAdding();
  }

  /// The collections and the sheet's state.
  final BookCollectionsController controller;

  Future<void> _setIn(
    BuildContext context,
    BookCollectionItem collection,
    bool checked,
  ) async {
    try {
      await controller.setIn(collection, checked);
    } catch (e) {
      if (context.mounted) {
        showMessage(
          context,
          Errors.message(
            e,
            checked
                ? 'add to "${collection.name}"'
                : 'take the books out of "${collection.name}"',
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final error = controller.sheetError;
      return QuarkBookCollectionSheet(
        collections: controller.items,
        checkedIds: controller.checkedIds,
        busyIds: controller.busyIds,
        isLoading: controller.sheetLoading,
        error: error == null
            ? null
            : Errors.message(error, 'load your collections'),
        onRetry: () => controller.startAdding(controller.adding),
        onToggle: (collection, checked) => _setIn(context, collection, checked),
        onNewCollection: () => BookCollectionNameDialog.show(
          context,
          title: 'New collection',
          submitLabel: 'Create',
          action: 'make the collection',
          onSave: controller.createWithBooks,
        ),
        onDone: () => Navigator.of(context).pop(),
      );
    },
  );
}

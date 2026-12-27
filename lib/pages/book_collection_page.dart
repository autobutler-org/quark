import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_collection_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/books/book_collection_header.dart';
import 'package:quark/widgets/books/book_collection_name_dialog.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark/widgets/books/books_body.dart';
import 'package:quark/widgets/books/books_sort_menu.dart';
import 'package:quark/widgets/books/books_view_toggle.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One of the reader's book collections (#4895), at
/// `/books/collections/<id>`: its books as a grid of covers or a list, in
/// the library's order and view, each opening in the file viewer.
///
/// Each book's menu takes it out of the collection, leaving the file alone.
/// Above the books, **Rename** and **Delete collection**; deleting asks
/// first and says plainly that the books themselves are not deleted. A
/// collection that is gone — deleted on another device — says so, with the
/// way back to Collections.
///
/// The bar has the way back to Collections and the sort menu, and on a wide
/// bar the grid/list switch; a phone follows the view the library chose.
///
/// Key prefixes: `book_collection_back` on the bar's way back,
/// [BookCollectionHeader]'s `book_collection_rename` and
/// `book_collection_delete`, `book_collection_delete_confirm` and
/// `book_collection_delete_cancel` on the delete dialog, and [BooksBody]'s
/// on the books.
class BookCollectionPage extends StatefulWidget {
  /// Creates the page for the collection [id]. [controller] is for tests.
  const BookCollectionPage({required this.id, this.controller, super.key});

  /// The collection to show.
  final int id;

  /// The page's state; the real service when null.
  final BookCollectionController? controller;

  @override
  State<BookCollectionPage> createState() => _BookCollectionPageState();
}

class _BookCollectionPageState extends State<BookCollectionPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final BookCollectionController _controller =
      widget.controller ?? BookCollectionController(id: widget.id);

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) EventsService.instance.start();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  void _back() => context.go(AppRoutes.booksTab(BooksTab.collections));

  void _open(BookItem item) {
    final book = _controller.bookFor(item);
    if (book == null) return;
    final from = AppRoutes.bookCollection(widget.id);
    openFilePage(
      GoRouter.of(context),
      book.isAudiobook
          ? AppRoutes.audiobookPath(
              book.path,
              serial: book.deviceSerial,
              from: from,
            )
          : AppRoutes.viewFilePath(
              book.path,
              serial: book.deviceSerial,
              from: from,
            ),
    );
  }

  Future<void> _remove(BookItem item) async {
    try {
      await _controller.remove(item);
    } catch (e) {
      if (mounted) {
        showMessage(
          context,
          Errors.message(e, 'take the book out of the collection'),
        );
      }
    }
  }

  void _rename() => BookCollectionNameDialog.show(
    context,
    title: 'Rename collection',
    submitLabel: 'Rename',
    action: 'rename the collection',
    initialName: _controller.collection?.name ?? '',
    onSave: _controller.rename,
  );

  Future<void> _delete() async {
    final name = _controller.collection?.name ?? 'this collection';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ConfirmDeleteDialog(
        title: 'Delete "$name"?',
        body:
            'Only the collection is deleted. The books in it are not deleted: '
            'they stay in your library and in Files.',
        keyPrefix: 'book_collection_delete',
        confirmLabel: 'Delete collection',
        onConfirm: () => Navigator.of(ctx).pop(true),
        onCancel: () => Navigator.of(ctx).pop(false),
      ),
    );
    if (confirmed != true) return;
    try {
      await _controller.delete();
      if (mounted) _back();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'delete the collection'));
      }
    }
  }

  Widget _cover(BuildContext context, BookItem item) {
    final book = _controller.bookFor(item);
    return book == null
        ? const SizedBox.shrink()
        : BookCoverImage(
            path: book.path,
            serial: book.deviceSerial,
            version: book.coverVersion,
          );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final collection = _controller.item;
        return QuarkPageScaffold(
          title: collection?.name ?? 'Collection',
          icon: QuarkIcons.bookmarks,
          onRefresh: manualRefresh,
          isRefreshing: isRefreshing,
          drawer: const AppDrawer(activeSection: QuarkDrawerSection.books),
          actions: [
            QuarkBarIconButton(
              key: const ValueKey('book_collection_back'),
              icon: QuarkIcons.arrow_back,
              tooltip: 'Back to collections',
              onPressed: _back,
            ),
            if (!QuarkAppBar.isCompact(context))
              BooksViewToggle(
                view: _controller.view,
                onView: _controller.setView,
              ),
            BooksSortMenu(sort: _controller.sort, onSort: _controller.setSort),
          ],
          body: _controller.missing
              ? EmptyStateWidget(
                  icon: QuarkIcons.bookmarks,
                  headline: 'This collection is gone',
                  subtext:
                      'It may have been deleted on another device. '
                      'Your books are still in your library.',
                  action: FilledButton(
                    key: const ValueKey('book_collection_missing_back'),
                    onPressed: _back,
                    child: const Text('Back to collections'),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (collection != null)
                      BookCollectionHeader(
                        collection: collection,
                        onRename: _rename,
                        onDelete: _delete,
                      ),
                    // A phone's bar has no refresh button, so the books pull
                    // to refresh (#4150).
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: manualRefresh,
                        child: BooksBody(
                          loading:
                              isInitialLoad &&
                              collection == null &&
                              _controller.error == null,
                          error: _controller.error,
                          books: _controller.items,
                          view: _controller.view,
                          onRetry: manualRefresh,
                          onOpen: _open,
                          onRemoveFromCollection: _remove,
                          coverBuilder: _cover,
                          emptyHeadline: 'No books in this collection yet',
                          emptySubtext:
                              'In the library, open a book\'s menu and choose '
                              'Add to collection.',
                        ),
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

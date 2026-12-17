import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/controllers/file_browser_events_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark/widgets/books/books_body.dart';
import 'package:quark/widgets/books/books_sort_menu.dart';
import 'package:quark/widgets/books/books_view_toggle.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Books page: every PDF and EPUB on the Quark as a grid of covers or a
/// list, in the order the reader picks, each opening in the file viewer Files
/// uses, on the drive the book is on (#1678, #3712, #4889).
///
/// The bar holds the grid/list switch ([BooksViewToggle]) and the sort menu
/// ([BooksSortMenu]); both choices are remembered on the device by
/// [BooksController].
///
/// Above the books, the Continue reading shelf holds the ones in progress
/// (#4891). Each book's menu marks it finished, or unread after asking,
/// since unread forgets where the reader stopped.
class BooksPage extends StatefulWidget {
  /// Creates the page; [controller] is for tests, which pass one with a fake
  /// service. [events] is the file-tree stream; null listens to the Quark's.
  const BooksPage({this.controller, this.events, super.key});

  /// The page's state; the real service when null.
  final BooksController? controller;

  /// File-tree events that refresh the list. Null follows [EventsService].
  final Stream<FileEvent>? events;

  @override
  State<BooksPage> createState() => _BooksPageState();
}

class _BooksPageState extends State<BooksPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final BooksController _controller =
      widget.controller ?? BooksController();
  late final FileBrowserEventsController _events;

  @override
  void initState() {
    super.initState();
    if (widget.events == null) EventsService.instance.start();
    // Books lists every drive, so an upload, move, delete or restore anywhere
    // can change it. An empty folder means the whole tree to the events
    // controller, and its debounce keeps a burst to one refresh (#3712).
    _events = FileBrowserEventsController(
      events: widget.events,
      currentFolder: () => '',
      isBusy: () => false,
      onRefresh: manualRefresh,
    );
  }

  @override
  void dispose() {
    _events.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  void _open(BookItem item) {
    final book = _controller.bookFor(item);
    if (book == null) return;
    context.go(
      AppRoutes.viewFilePath(
        book.path,
        serial: book.deviceSerial,
        from: AppRoutes.books,
      ),
    );
  }

  Future<void> _markFinished(BookItem item) async {
    try {
      await _controller.markFinished(item);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'mark the book finished'));
      }
    }
  }

  Future<void> _markUnread(BookItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ConfirmDeleteDialog(
        title: 'Mark "${item.title}" as unread?',
        body: 'This forgets where you stopped reading.',
        keyPrefix: 'book_unread',
        confirmLabel: 'Mark as unread',
        destructive: false,
        onConfirm: () => Navigator.of(ctx).pop(true),
        onCancel: () => Navigator.of(ctx).pop(false),
      ),
    );
    if (confirmed != true) return;
    try {
      await _controller.markUnread(item);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'mark the book unread'));
      }
    }
  }

  Widget _cover(BuildContext context, BookItem item) {
    final book = _controller.bookFor(item);
    return book == null ? const SizedBox.shrink() : BookCoverImage(book: book);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => QuarkPageScaffold(
        title: 'Books',
        icon: QuarkIcons.menu_book_outlined,
        onRefresh: manualRefresh,
        isRefreshing: isRefreshing,
        drawer: const AppDrawer(activeSection: QuarkDrawerSection.books),
        actions: [
          BooksViewToggle(view: _controller.view, onView: _controller.setView),
          BooksSortMenu(sort: _controller.sort, onSort: _controller.setSort),
        ],
        // A phone's bar has no refresh button, so the books pull to refresh
        // (#4150).
        body: RefreshIndicator(
          onRefresh: manualRefresh,
          child: BooksBody(
            loading: isInitialLoad && _controller.books.isEmpty,
            error: _controller.error,
            books: _controller.items,
            shelf: _controller.shelf,
            onMarkFinished: _markFinished,
            onMarkUnread: _markUnread,
            view: _controller.view,
            onRetry: manualRefresh,
            onOpen: _open,
            coverBuilder: _cover,
          ),
        ),
      ),
    );
  }
}

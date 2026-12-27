import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_group_controller.dart';
import 'package:quark/models/author_rename.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart' show showMessage;
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark/widgets/books/books_body.dart';
import 'package:quark/widgets/books/rename_author_dialog.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One author's books at `/books/authors/<name>`, or one series' at
/// `/books/series/<name>` (#4893), as a grid of covers or a list in the
/// library's view, each opening in the file viewer and coming back here.
///
/// An author's books are in title order. A series' are in series order,
/// each titled with its number. "Unknown author" holds the books that name
/// none. A name with no books — the last one moved away — says so, with the
/// way back.
///
/// An author can be renamed, or merged with another spelling (#5230). The page
/// then moves to the new name's address, with **Undo** in the message.
///
/// Key prefixes: `book_group_rename` on **Rename author**, `book_group_back` on the bar's way back to the Authors or
/// Series tab, and [BooksBody]'s on the books.
class BookGroupPage extends StatefulWidget {
  /// Creates the page for the author or series [name], as [kind] says.
  /// [controller] is for tests.
  const BookGroupPage({
    required this.kind,
    required this.name,
    this.controller,
    super.key,
  });

  /// Whether [name] is an author or a series.
  final BookGroupKind kind;

  /// The author's or the series' name; an empty author is "Unknown author".
  final String name;

  /// The page's state; the real service when null.
  final BookGroupController? controller;

  @override
  State<BookGroupPage> createState() => _BookGroupPageState();
}

class _BookGroupPageState extends State<BookGroupPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final BookGroupController _controller =
      widget.controller ??
      BookGroupController(kind: widget.kind, name: widget.name);

  bool get _isAuthor => widget.kind == BookGroupKind.author;

  String get _here => _isAuthor
      ? AppRoutes.bookAuthor(widget.name)
      : AppRoutes.bookSeries(widget.name);

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  void _back() => context.go(
    AppRoutes.booksTab(_isAuthor ? BooksTab.authors : BooksTab.series),
  );

  void _open(BookItem item) {
    final book = _controller.bookFor(item);
    if (book == null) return;
    openFilePage(
      GoRouter.of(context),
      book.isAudiobook
          ? AppRoutes.audiobookPath(
              book.path,
              serial: book.deviceSerial,
              from: _here,
            )
          : AppRoutes.viewFilePath(
              book.path,
              serial: book.deviceSerial,
              from: _here,
            ),
    );
  }

  Future<void> _rename() async {
    final (:to, :done) =
        await RenameAuthorDialog.show(context, _controller) ??
        (to: '', done: null);
    if (done == null || !mounted) return;
    if (done.changed == 0) {
      showMessage(
        context,
        done.leftAlone > 0
            ? Errors.booksNotRenamed(done.leftAlone, all: true)
            : 'No books changed.',
      );
      return;
    }
    final router = GoRouter.of(context);
    final messenger = ScaffoldMessenger.of(context);
    showMessage(
      context,
      [
        done.changed == 1
            ? '1 book is now by $to.'
            : '${done.changed} books are now by $to.',
        if (done.leftAlone > 0) Errors.booksNotRenamed(done.leftAlone),
      ].join(' '),
      duration: const Duration(seconds: 10),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => _undoRename(done, to, router, messenger),
      ),
    );
    router.go(AppRoutes.bookAuthor(to));
  }

  /// Undoes [done] and goes back to the old name, if the new one's page is
  /// still the one showing. This page has gone by then, so it works from
  /// [router] and [messenger].
  Future<void> _undoRename(
    AuthorRename done,
    String to,
    GoRouter router,
    ScaffoldMessengerState messenger,
  ) async {
    try {
      await _controller.undoRename(done);
      // Not when a book is open over it.
      final here = router.state.uri.toString();
      if (here == AppRoutes.bookAuthor(to)) router.go(_here);
    } catch (e) {
      if (messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(Errors.message(e, 'undo the rename'))),
        );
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
      builder: (context, _) => QuarkPageScaffold(
        title: _controller.title,
        icon: _isAuthor
            ? QuarkIcons.person_outline
            : QuarkIcons.menu_book_outlined,
        onRefresh: manualRefresh,
        isRefreshing: isRefreshing,
        drawer: const AppDrawer(activeSection: QuarkDrawerSection.books),
        actions: [
          if (_controller.canRename)
            QuarkBarIconButton(
              key: const ValueKey('book_group_rename'),
              icon: QuarkIcons.edit_outlined,
              tooltip: 'Rename author',
              onPressed: _rename,
            ),
          QuarkBarIconButton(
            key: const ValueKey('book_group_back'),
            icon: QuarkIcons.arrow_back,
            tooltip: _isAuthor ? 'Back to authors' : 'Back to series',
            onPressed: _back,
          ),
        ],
        // A phone's bar has no refresh button, so the books pull to refresh
        // (#4150).
        body: RefreshIndicator(
          onRefresh: manualRefresh,
          child: BooksBody(
            loading: !_controller.hasListed && _controller.error == null,
            error: _controller.error,
            books: _controller.items,
            view: _controller.view,
            onRetry: manualRefresh,
            onOpen: _open,
            coverBuilder: _cover,
            emptyHeadline: _isAuthor
                ? 'No books by this author'
                : 'No books in this series',
            emptySubtext:
                'They may have been moved or deleted. Your other books are '
                'still in your library.',
          ),
        ),
      ),
    );
  }
}

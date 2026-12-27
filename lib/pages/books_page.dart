import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/book_collections_controller.dart';
import 'package:quark/controllers/book_notes_controller.dart';
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/controllers/file_browser_events_controller.dart';
import 'package:quark/controllers/reading_insights_controller.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/book_offline_text.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark/widgets/books/add_to_collection_sheet.dart';
import 'package:quark/widgets/books/book_collection_name_dialog.dart';
import 'package:quark/widgets/books/book_collections_body.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark/widgets/books/book_details_sheet.dart';
import 'package:quark/widgets/books/book_edit_dialog.dart';
import 'package:quark/widgets/books/book_groups_body.dart';
import 'package:quark/widgets/books/book_notes_body.dart';
import 'package:quark/widgets/books/books_body.dart';
import 'package:quark/widgets/books/books_insights_body.dart';
import 'package:quark/widgets/books/books_insights_menu.dart';
import 'package:quark/widgets/books/books_sort_menu.dart';
import 'package:quark/widgets/books/books_view_toggle.dart';
import 'package:quark/widgets/books/reading_goals_dialog.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark/widgets/file_browser/upload_conflict_prompt.dart';
import 'package:quark/widgets/file_type_search_bar.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/upload_drop_zone.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Books page: every PDF and EPUB on the Quark as a grid of covers or a
/// list, in the order the reader picks, each opening in the file viewer Files
/// uses, on the drive the book is on (#1678, #3712, #4889).
///
/// It has six tabs with their own URLs (#4893, #4895, #4918, #5454):
/// Library, every book; Authors, each author with how many books they wrote,
/// and "Unknown author" for the books that name none; Series, each series
/// with its first cover; Collections, the shelves the reader made; Notes,
/// the books the reader has bookmarked, highlighted or written a note in,
/// the latest marked first; and Insights, the reader's weekly reading bars,
/// streaks, books finished this year, and current-book reading time. An
/// author, a series or a collection opens its own page, and a book in Notes
/// opens with its notebook showing.
/// **New collection** in the Collections tab's bar makes one; **Settings** in
/// the Insights tab's bar toggles or clears reading history.
///
/// In the Library, the bar holds the grid/list switch ([BooksViewToggle])
/// and the sort menu ([BooksSortMenu]); both choices are remembered on the
/// device by [BooksController]. A wide bar also has **Select**; on a phone,
/// whose bar has room for two actions, each book's menu offers it. While
/// selecting, the bar becomes a [FileSelectionBar] with **Add to
/// collection** for the books picked.
///
/// Above the books, the Continue reading shelf holds the ones in progress
/// (#4891). Each book's menu marks it finished, or unread after asking,
/// since unread forgets where the reader stopped, and adds it to a
/// collection.
///
/// Under the bar, the search field Docs, Sheets and Slides share narrows the
/// books by title, author or series as the reader types, and
/// [QuarkBookFilterBar]'s chips by reading state, kind and drive (#4892).
/// Both are kept while the page is open and reset when it is left.
///
/// Each book's menu also offers **About this book** (#4896): a sheet, a side
/// panel on a wide screen, with what the book says about itself, the file
/// and where it is kept, and the reader's history with it. From there the
/// reader opens the book, marks it, adds it to a collection, downloads it,
/// or goes to its folder in Files.
///
/// **Add books** (#4900), a chip in the Library's bar or, on a phone, the
/// button floating over it, and a button in the empty library, opens the
/// device's file picker on PDF and EPUB files. Dropping files on the
/// Library does the same on the web. [BooksController.addBooks] sends them
/// to the Books folder through the upload queue Files uses, and the list
/// fills in as they land.
///
/// Key prefixes: `books_select` on the bar's Select, `books_new_collection`
/// on New collection, `books_add` on Add books, `books_add_empty` on the
/// empty library's, and `books_selection_add_to_collection` on the
/// selection bar's Add to collection.
class BooksPage extends StatefulWidget {
  /// Creates the page on [tab]; [controller], [collections], [notes], and
  /// [insights] are for tests, which pass ones with fake services. [events] is the
  /// file-tree stream; null listens to the Quark's.
  const BooksPage({
    this.tab = BooksTab.library,
    this.onTabSelected,
    this.controller,
    this.collections,
    this.notes,
    this.insights,
    this.offlineBooks,
    this.events,
    super.key,
  });

  /// The tab to show.
  final BooksTab tab;

  /// Called with the tab the reader picked. Null keeps the choice in the
  /// view.
  final ValueChanged<BooksTab>? onTabSelected;

  /// The library's state; the real service when null.
  final BooksController? controller;

  /// The collections' state; the real service when null.
  final BookCollectionsController? collections;

  /// The marked books' state; the real service when null.
  final BookNotesController? notes;

  /// The reading insights state; the real service when null.
  final ReadingInsightsController? insights;

  /// Offline books coordinator; [BookOfflineController.instance] when null.
  final BookOfflineController? offlineBooks;

  /// File-tree events that refresh the list. Null follows [EventsService].
  final Stream<FileEvent>? events;

  @override
  State<BooksPage> createState() => _BooksPageState();
}

class _BooksPageState extends State<BooksPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final BookOfflineController _offline =
      widget.offlineBooks ??
      widget.controller?.offlineBooks ??
      BookOfflineController.instance;
  late final BooksController _controller =
      widget.controller ?? BooksController(offlineBooks: _offline);
  late final BookCollectionsController _collections =
      widget.collections ?? BookCollectionsController();
  late final BookNotesController _notes = widget.notes ?? BookNotesController();
  late final ReadingInsightsController _insights =
      widget.insights ?? ReadingInsightsController();
  late final FileBrowserEventsController _events;
  final _search = TextEditingController();
  late final StreamSubscription<String> _addReports;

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
    _search.addListener(() => _controller.setQuery(_search.text));
    _addReports = _controller.addReports.listen((report) {
      if (mounted) showMessage(context, report);
    });
    // Adding a book whose name the Books folder already has asks, as Files
    // does; the queue outlives the page, so whichever is open answers.
    UploadManager.instance.conflictResolver = _askAboutNameClash;
  }

  Future<UploadConflictAnswer> _askAboutNameClash(
    String fileName, {
    required bool offerApplyToAll,
  }) async {
    if (!mounted) return const UploadConflictAnswer(choice: null);
    return showUploadConflictDialog(
      context,
      fileName,
      offerApplyToAll: offerApplyToAll,
    );
  }

  @override
  void didUpdateWidget(BooksPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Selecting belongs to the Library; leaving it ends the selection.
    if (widget.tab != BooksTab.library && _controller.selecting) {
      _controller.stopSelecting();
    }
  }

  @override
  void dispose() {
    if (UploadManager.instance.conflictResolver == _askAboutNameClash) {
      UploadManager.instance.conflictResolver = null;
    }
    unawaited(_addReports.cancel());
    _events.dispose();
    _search.dispose();
    if (widget.controller == null) _controller.dispose();
    if (widget.collections == null) _collections.dispose();
    if (widget.notes == null) _notes.dispose();
    if (widget.insights == null) _insights.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() async {
    await Future.wait([
      _controller.refresh(),
      _controller.refreshGroups(),
      _collections.refresh(),
      _notes.refresh(),
      _insights.refresh(),
    ]);
  }

  Future<void> _pickBooks() async => _addBooks(await _controller.pickBooks());

  Future<void> _dropBooks(List<DropItem> items) async {
    final List<PendingUpload> files;
    try {
      files = _controller.filesFromDrop(items);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'read the dropped files'));
      }
      return;
    }
    await _addBooks(files);
  }

  /// Adds the books among [files] and says what happened: how many are on
  /// their way, and how many were not books.
  Future<void> _addBooks(List<PendingUpload> files) async {
    if (files.isEmpty || !mounted) return;
    final AddBooksOutcome? outcome;
    try {
      outcome = await _controller.addBooks(
        files,
        chooseDrive: (targets, initial, notice) async => mounted
            ? showDeviceUploadPicker(
                context,
                targets,
                initial: initial,
                notice: notice,
              )
            : null,
      );
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'add your books'));
      return;
    }
    if (outcome == null || !mounted) return;
    final (:added, :refused) = outcome;
    showMessage(
      context,
      [
        if (added > 0)
          added == 1
              ? 'Adding 1 book. It shows up here when it is ready.'
              : 'Adding $added books. They show up here as they are ready.',
        if (refused > 0) Errors.notBooks(refused),
      ].join(' '),
    );
  }

  void _open(BookItem item) {
    if (_controller.selecting) {
      _controller.toggleSelected(item);
      return;
    }
    final book = _controller.bookFor(item);
    if (book != null) {
      openFilePage(
        GoRouter.of(context),
        book.isText
            ? AppRoutes.bookReaderPath(
                book.path,
                serial: book.deviceSerial,
                from: AppRoutes.books,
              )
            : book.isAudiobook
            ? AppRoutes.audiobookPath(
                book.path,
                serial: book.deviceSerial,
                from: AppRoutes.books,
              )
            : AppRoutes.viewFilePath(
                book.path,
                serial: book.deviceSerial,
                from: AppRoutes.books,
              ),
      );
      return;
    }
    final finished = _insights.finishedEntryFor(item);
    if (finished == null) return;
    openFilePage(
      GoRouter.of(context),
      AppRoutes.viewFilePath(
        finished.relPath,
        serial: finished.deviceSerial,
        from: AppRoutes.booksTab(BooksTab.insights),
      ),
    );
  }

  /// Opens About this book for [item]; closing it drops its state.
  Future<void> _about(BookItem item) async {
    _controller.openAbout(item);
    await showQuarkSheet<void>(
      context,
      title: 'About this book',
      sidePanelOnWide: true,
      builder: (sheetContext) => BookDetailsSheet(
        controller: _controller,
        onRead: (book) {
          Navigator.of(sheetContext).pop();
          _open(book);
        },
        onMarkFinished: _markFinished,
        onMarkUnread: _markUnread,
        onDownload: _download,
        onSaveOffline: _offline.isSupported ? _saveOffline : null,
        onCancelOffline: _offline.isSupported ? _cancelOffline : null,
        onRemoveOffline: _offline.isSupported ? _removeOffline : null,
        saveOfflineLabel: BookOfflineText.saveAction(),
        removeOfflineLabel: BookOfflineText.removeAction(),
        savedOfflineLabel: BookOfflineText.savedBadge(),
        onShowInFiles: (book) {
          Navigator.of(sheetContext).pop();
          _showInFiles(book);
        },
        onAddToCollection: _addToCollection,
        onEdit: (book) => BookEditDialog.show(context, _controller, book),
      ),
    );
    _controller.closeAbout();
  }

  Future<void> _download(BookItem item) async {
    final book = _controller.bookFor(item);
    if (book == null) return;
    await downloadViewedFile(
      context,
      path: book.path,
      serial: book.deviceSerial,
      name: book.fileName,
    );
  }

  Future<void> _saveOffline(BookItem item) async {
    final book = _controller.bookFor(item);
    if (book == null) return;
    try {
      await _offline.saveBook(book);
      if (mounted) {
        showMessage(context, BookOfflineText.savedNotice(book.displayTitle));
      }
    } on BookOfflineCanceledException {
      return;
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'save the book'));
      }
    }
  }

  void _cancelOffline(BookItem item) => _offline.cancelDownload(item.id);

  Future<void> _removeOffline(BookItem item) async {
    if (_controller.isOffline && _offline.pendingSyncCount > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => ConfirmDeleteDialog(
          title: '${BookOfflineText.removeAction()}?',
          body: BookOfflineText.removeWhileOfflineNote(),
          keyPrefix: 'book_offline_remove',
          confirmLabel: BookOfflineText.removeAction(),
          onConfirm: () => Navigator.of(ctx).pop(true),
          onCancel: () => Navigator.of(ctx).pop(false),
        ),
      );
      if (confirmed != true) return;
    }
    await _offline.removeBook(item.id);
    if (mounted) {
      showMessage(context, BookOfflineText.removedNotice(item.title));
    }
  }

  Future<void> _confirmRemoveAllOffline() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ConfirmDeleteDialog(
        title: 'Remove all saved books?',
        body: _controller.isOffline && _offline.pendingSyncCount > 0
            ? BookOfflineText.removeWhileOfflineNote()
            : 'This removes every book saved on '
                  '${BookOfflineText.deviceNoun()}. Books on your Quark stay '
                  'untouched.',
        keyPrefix: 'book_offline_remove_all',
        confirmLabel: 'Remove all',
        onConfirm: () => Navigator.of(ctx).pop(true),
        onCancel: () => Navigator.of(ctx).pop(false),
      ),
    );
    if (confirmed != true) return;
    await _offline.removeAll();
    if (mounted) {
      showMessage(
        context,
        'Removed all books from ${BookOfflineText.deviceNoun()}.',
      );
    }
  }

  void _showInFiles(BookItem item) {
    final book = _controller.bookFor(item);
    if (book == null) return;
    context.go(
      AppRoutes.filesPath(
        book.isFolder ? book.path : book.folder,
        serial: book.deviceSerial,
      ),
    );
  }

  Future<void> _markFinished(BookItem item) async {
    try {
      await _controller.markFinished(item);
      await _insights.refresh();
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
        body: item.isAudiobook
            ? 'This forgets where you stopped listening.'
            : 'This forgets where you stopped reading.',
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
      await _insights.refresh();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'mark the book unread'));
      }
    }
  }

  void _addToCollection(BookItem item) {
    final book = _controller.bookFor(item);
    if (book == null) return;
    AddToCollectionSheet.show(context, _collections, [book]);
  }

  Future<void> _addSelectedToCollection() async {
    await AddToCollectionSheet.show(
      context,
      _collections,
      _controller.selectedBooks,
    );
    _controller.stopSelecting();
  }

  Future<void> _newCollection() async {
    var made = 0;
    await BookCollectionNameDialog.show(
      context,
      title: 'New collection',
      submitLabel: 'Create',
      action: 'make the collection',
      onSave: (name) async => made = (await _collections.create(name)).id,
    );
    if (made != 0 && mounted) context.go(AppRoutes.bookCollection(made));
  }

  void _openCollection(BookCollectionItem item) {
    final collection = _collections.collectionFor(item);
    if (collection == null) return;
    context.go(AppRoutes.bookCollection(collection.id));
  }

  void _openGroup(BookGroupKind kind, BookGroupItem item) {
    final group = _controller.groupFor(kind, item);
    if (group == null) return;
    context.go(
      kind == BookGroupKind.author
          ? AppRoutes.bookAuthor(group.name)
          : AppRoutes.bookSeries(group.name),
    );
  }

  Widget _groupCover(
    BuildContext context,
    BookGroupKind kind,
    BookGroupItem item,
  ) {
    final group = _controller.groupFor(kind, item);
    return group == null
        ? const SizedBox.shrink()
        : BookCoverImage(
            path: group.coverPath,
            serial: group.coverSerial,
            version: group.coverVersion,
          );
  }

  Future<void> _editReadingGoals() async {
    await ReadingGoalsDialog.show(
      context,
      initial: _insights.goals,
      onSave: _insights.setGoals,
    );
  }

  Future<void> _toggleKeepHistory(bool enabled) async {
    try {
      await _insights.setKeepHistory(enabled);
    } catch (e) {
      if (mounted) {
        showMessage(
          context,
          Errors.message(e, 'save your reading history setting'),
        );
      }
    }
  }

  Future<void> _confirmClearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ConfirmDeleteDialog(
        title: 'Clear your reading history?',
        body:
            'This removes your daily reading times and streaks. Your place in '
            'each book, finished books, and notes are kept.',
        keyPrefix: 'reading_history_clear',
        confirmLabel: 'Clear history',
        onConfirm: () => Navigator.of(ctx).pop(true),
        onCancel: () => Navigator.of(ctx).pop(false),
      ),
    );
    if (confirmed != true) return;
    try {
      await _insights.clearReadingHistory();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'clear your reading history'));
      }
    }
  }

  void _clearFilters() {
    _controller.clearFilters();
    _search.clear();
  }

  /// Opens a book from the Notes tab with its notebook showing; closing it
  /// comes back to the tab.
  void _openNotebook(BookItem item) {
    final marked = _notes.bookFor(item);
    if (marked == null) return;
    final from = AppRoutes.booksTab(BooksTab.notes);
    openFilePage(
      GoRouter.of(context),
      marked.isPdf
          ? AppRoutes.viewFilePath(
              marked.relPath,
              serial: marked.deviceSerial,
              from: from,
              notebook: true,
            )
          : AppRoutes.bookReaderPath(
              marked.relPath,
              serial: marked.deviceSerial,
              from: from,
              notebook: true,
            ),
    );
  }

  Widget _cover(BuildContext context, BookItem item) {
    final book = _controller.bookFor(item);
    if (book != null) {
      return BookCoverImage(
        path: book.path,
        serial: book.deviceSerial,
        version: book.coverVersion,
      );
    }
    final finished = _insights.finishedEntryFor(item);
    return finished == null
        ? const SizedBox.shrink()
        : BookCoverImage(path: finished.relPath, serial: finished.deviceSerial);
  }

  Widget _collectionCover(BuildContext context, BookCollectionItem item) {
    final collection = _collections.collectionFor(item);
    return collection == null
        ? const SizedBox.shrink()
        : BookCoverImage(
            path: collection.coverPath,
            serial: collection.coverSerial,
            version: collection.coverVersion,
          );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _controller,
        _collections,
        _notes,
        _insights,
        _offline,
      ]),
      builder: (context, _) {
        final selectedIds = _controller.selectedIds;
        final phone = QuarkAppBar.isCompact(context);
        final library = widget.tab == BooksTab.library;
        final currentShelfItem = _controller.shelf.isNotEmpty
            ? _controller.shelf.first
            : null;
        final currentBook = currentShelfItem == null
            ? null
            : _controller.bookFor(currentShelfItem);
        final currentBookSeconds = currentBook == null
            ? 0
            : _insights.secondsForBook(currentBook);
        return QuarkPageScaffold(
          title: 'Books',
          icon: QuarkIcons.menu_book_outlined,
          onRefresh: manualRefresh,
          isRefreshing: isRefreshing,
          drawer: const AppDrawer(activeSection: QuarkDrawerSection.books),
          appBar: selectedIds == null
              ? null
              : FileSelectionBar(
                  selectedCount: selectedIds.length,
                  totalCount: _controller.items.length,
                  onSelectAll: _controller.selectAll,
                  onDeselectAll: _controller.deselectAll,
                  onCancel: _controller.stopSelecting,
                  showDelete: false,
                  actions: [
                    QuarkBarChip(
                      key: const ValueKey('books_selection_add_to_collection'),
                      icon: QuarkIcons.playlist_add,
                      label: 'Add to collection',
                      tooltip: 'Add the selected books to a collection',
                      onPressed: selectedIds.isEmpty
                          ? null
                          : _addSelectedToCollection,
                    ),
                  ],
                ),
          actions: switch (widget.tab) {
            BooksTab.library => [
              // A phone's bar has room for two actions; Add books floats
              // over the list there instead.
              if (!phone)
                QuarkBarChip(
                  key: const ValueKey('books_add'),
                  icon: QuarkIcons.add,
                  label: 'Add books',
                  tooltip: 'Add books from this device',
                  onPressed: _pickBooks,
                ),
              if (!phone && _controller.items.isNotEmpty)
                QuarkBarIconButton(
                  key: const ValueKey('books_select'),
                  icon: QuarkIcons.check_circle_outline,
                  tooltip: 'Select',
                  onPressed: _controller.startSelecting,
                ),
              if (!phone)
                QuarkBarIconButton(
                  key: const ValueKey('books_read_on_device'),
                  icon: QuarkIcons.devices,
                  tooltip: 'Read on another device',
                  onPressed: () =>
                      context.go(AppRoutes.settingsTab(SettingsTab.account)),
                ),
              BooksViewToggle(
                view: _controller.view,
                onView: _controller.setView,
              ),
              BooksSortMenu(
                sort: _controller.sort,
                onSort: _controller.setSort,
              ),
            ],
            BooksTab.authors || BooksTab.series || BooksTab.notes => const [],
            BooksTab.collections => [
              QuarkBarChip(
                key: const ValueKey('books_new_collection'),
                icon: QuarkIcons.add,
                label: 'New collection',
                tooltip: 'Make a new collection',
                onPressed: _newCollection,
              ),
            ],
            BooksTab.insights => [
              BooksInsightsMenu(
                keepHistory: _insights.keepHistory,
                isBusy:
                    _insights.savingKeepHistory ||
                    _insights.clearingHistory ||
                    _insights.savingGoals,
                onEditGoals: _editReadingGoals,
                onToggleKeepHistory: _toggleKeepHistory,
                onClearHistory: _confirmClearHistory,
              ),
            ],
          },
          // The same key as the wide bar's chip: one action, one key.
          floatingActionButton: phone && library && selectedIds == null
              ? QuarkCreateFab(
                  key: const ValueKey('books_add'),
                  tooltip: 'Add books',
                  visible: true,
                  onPressed: _pickBooks,
                )
              : null,
          body: QuarkTabView(
            selectedIndex: widget.tab.index,
            onTabSelected: (i) =>
                widget.onTabSelected?.call(BooksTab.values[i]),
            tabs: [
              QuarkTab(
                label: 'Library',
                child: UploadDropZone(
                  enabled: library,
                  onDrop: _dropBooks,
                  child: Column(
                    children: [
                      if (_controller.isOffline)
                        BookOfflineBanner(
                          headline: BookOfflineText.offlineBannerHeadline(),
                          detail: BookOfflineText.offlineBannerDetail(
                            _offline.pendingSyncCount,
                          ),
                          onRetry: manualRefresh,
                        ),
                      if (_offline.isSupported &&
                          (_offline.savedCount > 0 ||
                              _controller.filters.savedOnly ||
                              _controller.isOffline))
                        BookOfflineStorageBar(
                          bookCount: _offline.savedCount,
                          usedBytes: _offline.totalBytes,
                          limitBytes: _offline.storageLimitBytes,
                          summary: BookOfflineText.storageSummary(
                            bookCount: _offline.savedCount,
                            usedBytes: _offline.totalBytes,
                            limitBytes: _offline.storageLimitBytes,
                          ),
                          onRemoveAll: _offline.savedCount > 0
                              ? _confirmRemoveAllOffline
                              : null,
                        ),
                      FileTypeSearchBar(
                        controller: _search,
                        hintText: 'Search by title, author or series',
                        keyPrefix: 'books',
                      ),
                      QuarkBookFilterBar(
                        status: _controller.filters.status,
                        kind: _controller.filters.kind,
                        drives: _controller.drives,
                        drive: _controller.filters.drive,
                        savedOnly:
                            _offline.isSupported &&
                                (_offline.savedCount > 0 ||
                                    _controller.filters.savedOnly ||
                                    _controller.isOffline)
                            ? _controller.filters.savedOnly
                            : null,
                        onSavedOnly:
                            _offline.isSupported &&
                                (_offline.savedCount > 0 ||
                                    _controller.filters.savedOnly ||
                                    _controller.isOffline)
                            ? _controller.setSavedOnly
                            : null,
                        onStatus: _controller.setStatus,
                        onKind: _controller.setKind,
                        onDrive: _controller.setDrive,
                      ),
                      // A phone's bar has no refresh button, so the books pull
                      // to refresh (#4150).
                      Expanded(
                        child: RefreshIndicator(
                          onRefresh: manualRefresh,
                          child: BooksBody(
                            loading:
                                isInitialLoad &&
                                _controller.books.isEmpty &&
                                _controller.shelf.isEmpty &&
                                !_controller.isOffline,
                            error: _controller.error,
                            books: _controller.items,
                            shelf: _controller.shelf,
                            listeningShelf: _controller.listeningShelf,
                            onMarkFinished: _markFinished,
                            onMarkUnread: _markUnread,
                            onAbout: _about,
                            onAddToCollection: _addToCollection,
                            onSelect: _controller.startSelecting,
                            onSaveOffline: _offline.isSupported
                                ? _saveOffline
                                : null,
                            onCancelOffline: _offline.isSupported
                                ? _cancelOffline
                                : null,
                            onRemoveOffline: _offline.isSupported
                                ? _removeOffline
                                : null,
                            saveOfflineLabel: BookOfflineText.saveAction(),
                            removeOfflineLabel: BookOfflineText.removeAction(),
                            savedOfflineLabel: BookOfflineText.savedBadge(),
                            selectedIds: selectedIds,
                            view: _controller.view,
                            onRetry: manualRefresh,
                            onOpen: _open,
                            coverBuilder: _cover,
                            filtered: _controller.filters.isActive,
                            onClearFilters: _clearFilters,
                            emptyHeadline: _controller.isOffline
                                ? BookOfflineText.offlineEmptyHeadline
                                : 'No books yet',
                            emptySubtext: _controller.isOffline
                                ? BookOfflineText.offlineEmptySubtext()
                                : 'Add PDF, EPUB and M4B books from this '
                                      'device. Books you put in Files show up '
                                      'here too.',
                            onAddBooks: _controller.isOffline
                                ? null
                                : _pickBooks,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              for (final (label, kind, groups) in [
                ('Authors', BookGroupKind.author, _controller.authors),
                ('Series', BookGroupKind.series, _controller.series),
              ])
                QuarkTab(
                  label: label,
                  child: RefreshIndicator(
                    onRefresh: manualRefresh,
                    child: BookGroupsBody(
                      kind: kind,
                      loading: !_controller.groupsLoaded,
                      error: _controller.groupsError,
                      groups: groups,
                      onRetry: manualRefresh,
                      onOpen: (item) => _openGroup(kind, item),
                      coverBuilder: (context, item) =>
                          _groupCover(context, kind, item),
                    ),
                  ),
                ),
              QuarkTab(
                label: 'Collections',
                child: RefreshIndicator(
                  onRefresh: manualRefresh,
                  child: BookCollectionsBody(
                    loading: !_collections.loaded,
                    error: _collections.error,
                    collections: _collections.items,
                    onRetry: manualRefresh,
                    onOpen: _openCollection,
                    onNewCollection: _newCollection,
                    coverBuilder: _collectionCover,
                  ),
                ),
              ),
              QuarkTab(
                label: 'Notes',
                child: RefreshIndicator(
                  onRefresh: manualRefresh,
                  child: BookNotesBody(
                    loading: !_notes.loaded,
                    error: _notes.error,
                    books: _notes.items(_controller.books),
                    summaryFor: _notes.summaryFor,
                    onRetry: manualRefresh,
                    onOpen: _openNotebook,
                    coverBuilder: _cover,
                  ),
                ),
              ),
              QuarkTab(
                label: 'Insights',
                child: RefreshIndicator(
                  onRefresh: manualRefresh,
                  child: BooksInsightsBody(
                    loading: !_insights.loaded,
                    error: _insights.error,
                    hasReading: _insights.hasReading,
                    keepHistory: _insights.keepHistory,
                    weekDays: _insights.weekDays,
                    weekTotalLabel: _insights.weekTotalLabel,
                    currentStreakDays: _insights.currentStreakDays,
                    longestStreakDays: _insights.longestStreakDays,
                    finishedBooks: _insights.finishedItems(_controller.books),
                    todayMinutes: _insights.todayMinutes,
                    dailyGoalMinutes: _insights.dailyGoalMinutes,
                    dailyGoalReached: _insights.dailyGoalReached,
                    yearlyGoalBooks: _insights.yearlyGoalBooks,
                    savingGoals: _insights.savingGoals,
                    onEditGoals: _editReadingGoals,
                    currentBook: currentShelfItem,
                    currentBookSeconds: currentBookSeconds,
                    onRetry: manualRefresh,
                    onOpenBook: _open,
                    coverBuilder: _cover,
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

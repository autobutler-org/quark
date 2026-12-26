import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_details.dart';
import 'package:quark/models/book_edit.dart';
import 'package:quark/models/book_filters.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/book_view.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/services/dropped_file_reader.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/books_config.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/folder_picker.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/subtitle_language.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        BookDetailsItem,
        BookDrive,
        BookEditValue,
        BookGroupItem,
        BookItem,
        BookKindFilter,
        BookStatusFilter,
        UploadTarget;
import 'package:shared_preferences/shared_preferences.dart';

/// Fetches the books on the Quark, in the order asked for, narrowed by the
/// filters' search, reading state and kind.
typedef ListBooksFn =
    Future<List<Book>> Function(BookSort sort, BookFilters filters);

/// Fetches the reader's in-progress books from `GET /api/v1/reading/recent`,
/// including plain-text files opened as books (#4911).
typedef ListRecentReadingFn = Future<List<RecentReading>> Function();

/// Fetches the drives the Quark manages, to name the one a book is on.
typedef ListDrivesFn = Future<List<StorageDevice>> Function();

/// Fetches what the Quark knows about a book past the listing; null when it
/// has not read the book yet.
typedef BookDetailsFn = Future<BookDetails?> Function(Book book);

/// Fetches a book's details as they read now beside its own, or drops every
/// correction to them.
typedef BookEditFn = Future<BookEdit> Function(Book book);

/// Corrects a book's details for everyone who can see it.
typedef SaveBookEditFn =
    Future<BookEdit> Function(Book book, BookEditValue value);

/// Makes a picture a book's cover for everyone who can see it.
typedef SaveBookCoverFn =
    Future<BookEdit> Function(Book book, Uint8List picture);

/// Asks for a picture on this device; null when the person picked none.
typedef PickCoverFn = Future<Uint8List?> Function();

/// Fetches the library's authors or its series.
typedef ListBookGroupsFn = Future<List<BookGroup>> Function();

/// Marks a book finished, or unread, for the signed-in reader.
typedef SetBookFinishedFn =
    Future<void> Function(Book book, {required bool finished});

/// Opens the device's file picker on the book formats; empty when the person
/// closed it.
typedef PickBooksFn = Future<List<PendingUpload>> Function();

/// Makes the folder [folderName] in [folderPath] on the drive [serial], null
/// for built-in storage. A folder already there is left as it is.
typedef CreateFolderFn =
    Future<void> Function(
      String folderPath,
      String folderName, {
      String? serial,
    });

/// Hands [uploads] to the app's upload queue, bound for [uploadPath] on the
/// drive [serial], null for built-in storage.
typedef EnqueueUploadsFn =
    void Function({
      required List<PendingUpload> uploads,
      required String uploadPath,
      String? serial,
      String? note,
    });

/// Asks the person which drive, of [targets], the books go to, starting on
/// [initial], with [notice] above the list when set. Null when they closed
/// the sheet.
typedef ChooseDriveFn =
    Future<UploadTarget?> Function(
      List<UploadTarget> targets,
      UploadTarget initial,
      String? notice,
    );

/// What [BooksController.addBooks] did: how many books it sent, and how many
/// files it turned away for not being books.
typedef AddBooksOutcome = ({int added, int refused});

Future<List<PendingUpload>> _pickBookFiles() =>
    pickFileUploads(extensions: BooksConfig.extensions);

Future<List<RecentReading>> _noRecent() async => const [];

/// State behind the Books page (#1678, #4889): the books the Quark found, in
/// the chosen order, and whether they show as a grid of covers or a list.
///
/// The order and the view are remembered on this device, under
/// [sortPrefKey] and [viewPrefKey], not synced through the Quark. The first
/// refresh waits for them, so the page never fetches one order and then
/// another. Choosing a new order fetches the books again; a fetch that lands
/// after a newer one began is dropped.
///
/// When the books span more than one drive, each one's [Book.deviceName]
/// names its drive — "Built-in storage", or the USB drive's name — so two
/// books of one name tell apart (#3980). A failed refresh keeps the listing
/// it had and sets [error]; the next good one clears it, as on Slides.
///
/// [shelf] is the Continue reading row (#4891): the books the reader has
/// opened and not finished, most recently read first, whatever [sort] is.
/// It comes from the same listing, which carries each book's last read time,
/// so it costs no second call. [markFinished] and [markUnread] change a
/// book's state on the Quark and fetch the books again.
///
/// [filters] narrow the library (#4892). The Quark does the searching and
/// filtering, so it is right however large the library is: [setQuery] waits
/// for [searchDebounce] of quiet typing before it asks, and [setStatus] and
/// [setKind] ask at once, taking any search still waiting with them. The
/// Quark has no drive filter, so [setDrive] narrows the listing it sent,
/// which is the whole library. While any filter is on, [shelf] is empty.
/// The filters live as long as the controller, so the page keeps them while
/// it is open and starts afresh when it is opened again.
///
/// [openAbout] picks the book About this book shows (#4896), [aboutItem].
/// What the listing holds shows at once, and the rest — publication,
/// description, when the reader started and finished it — once
/// [getDetails] answers; [aboutLoading] and [aboutError] say how that is
/// going. A refresh, or marking the book, brings the sheet up to date.
/// Someone who can change the book, [canEditAbout], corrects its title,
/// authors and series with [saveAboutEdit] and goes back to the book's own
/// with [dropAboutEdit] (#5228), and its cover with [saveAboutCover] and
/// [dropAboutCover] (#5229).
///
/// The Authors and Series tabs (#4893) list [authors] and [series], which
/// [refreshGroups] fetches from the Quark apart from the books, so typing a
/// search does not ask for them again. The Quark leaves out books that name
/// no author, so [authors] ends with "Unknown author" when the last listing
/// no filter narrowed had any. [nextInSeries] picks the book after one in
/// its series, for the reader.
///
/// While books are being selected (#4895), [selectedIds] holds the ones
/// picked, for **Add to collection**; it is null otherwise. A refresh keeps
/// the selection, and [selectedBooks] leaves out any book it dropped.
///
/// [addBooks] puts the person's own files in the library (#4900): it keeps
/// the ones in a book format ([BooksConfig.isBook]), makes the
/// [BooksConfig.folderName] folder where the account may write, and hands
/// the books to the upload queue Files uses. An admin's folder is at the top
/// of a drive, asked for when there is more than one, built-in storage
/// first; anyone else's is in their home on built-in storage (#5130). It
/// parses nothing; the Quark reads what lands. The listing refreshes as the
/// files land, from the page's file-tree events. Once the queue drains, [addReports] says how it went.
class BooksController extends ChangeNotifier with SafeNotifier {
  /// [listBooks] and [listDrives] default to the real services, and
  /// [isAdmin] and [currentUsername] to the signed-in account, so a test
  /// passes fakes.
  BooksController({
    ListBooksFn? listBooks,
    ListRecentReadingFn? listRecent,
    this.listDrives = StorageService.listDevices,
    this.setFinished = BooksService.setFinished,
    this.getDetails = BooksService.details,
    this.getEdit = BooksService.getEdit,
    this.saveEdit = BooksService.saveEdit,
    this.dropEdit = BooksService.dropEdit,
    this.saveCover = BooksService.saveCover,
    this.dropCover = BooksService.dropCover,
    this.pickCover = _pickCoverFile,
    this.listAuthors = BooksService.listAuthors,
    this.listSeries = BooksService.listSeries,
    this.searchDebounce = BooksConfig.searchDebounce,
    this.pickBooks = _pickBookFiles,
    this.createFolder = FilesService.createFolder,
    this.listUploadDrives = listDevicesFresh,
    EnqueueUploadsFn? enqueueUploads,
    Stream<UploadBatchResult>? uploadResults,
    bool Function()? isAdmin,
    String? Function()? currentUsername,
    BookOfflineController? offlineBooks,
  }) : listBooks = listBooks ?? BooksService.list,
       listRecent =
           listRecent ??
           (listBooks == null ? ReadingStateService.listRecent : _noRecent),
       enqueueUploads = enqueueUploads ?? UploadManager.instance.enqueue,
       _uploadResults = uploadResults ?? UploadManager.instance.results,
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _currentUsername =
           currentUsername ?? (() => AppSettings.instance.username),
       _offlineBooks = offlineBooks ?? BookOfflineController.instance {
    _offlineBooks.addListener(_onOfflineBooksChanged);
    _loaded = _load();
  }

  final ListBooksFn listBooks;
  final ListRecentReadingFn listRecent;
  final ListDrivesFn listDrives;
  final SetBookFinishedFn setFinished;
  final BookDetailsFn getDetails;
  final BookEditFn getEdit;
  final SaveBookEditFn saveEdit;
  final BookEditFn dropEdit;
  final SaveBookCoverFn saveCover;
  final BookEditFn dropCover;

  /// Opens the picture picker for Change cover. Throws a 413 [ApiException]
  /// for one the Quark would refuse for its size, before reading it.
  final PickCoverFn pickCover;
  final ListBookGroupsFn listAuthors;
  final ListBookGroupsFn listSeries;

  /// Opens the file picker for Add books.
  final PickBooksFn pickBooks;

  /// Makes the Books folder.
  final CreateFolderFn createFolder;

  /// The drives a book can be added to, as they are now.
  final ListDrivesFn listUploadDrives;

  /// Sends the books, through the queue Files uses.
  final EnqueueUploadsFn enqueueUploads;

  final Stream<UploadBatchResult> _uploadResults;
  final bool Function() _isAdmin;
  final String? Function() _currentUsername;
  final BookOfflineController _offlineBooks;
  StreamSubscription<UploadBatchResult>? _resultsSub;
  final _addReports = StreamController<String>.broadcast();
  bool _adding = false;
  bool _offlineMode = false;

  /// Whether Books is currently showing locally saved books because the Quark
  /// could not be reached (#4920).
  bool get isOffline => _offlineMode;

  /// The offline book coordinator backing badges, storage use, and offline
  /// browsing.
  BookOfflineController get offlineBooks => _offlineBooks;

  void _onOfflineBooksChanged() {
    if (isDisposed) return;
    if (_offlineMode) {
      unawaited(_refreshOffline());
      return;
    }
    _apply();
    notifyListeners();
  }

  /// How long typing waits before [setQuery] asks the Quark.
  final Duration searchDebounce;

  /// The most books on the Continue reading shelf.
  static const maxShelf = 10;

  /// What a book on the internal drive says it is on, as backups name it.
  static const builtInName = 'Built-in storage';

  /// What a book says it is on when its USB drive has no name the Quark gave.
  static const unnamedDriveName = 'USB drive';

  /// What the books that name no author are listed under.
  static const unknownAuthorName = 'Unknown author';

  /// [unknownAuthorName]'s [BookGroupItem.id]: a name no author writes.
  static const unknownAuthorId = '-';

  /// Where the device keeps the chosen order.
  static const sortPrefKey = 'books_sort';

  /// Where the device keeps the chosen view.
  static const viewPrefKey = 'books_view';

  late final Future<void> _loaded;
  SharedPreferences? _prefs;
  List<Book> _listing = const [];
  List<Book> _recentBooks = const [];
  List<Book> _books = const [];
  List<BookItem> _items = const [];
  List<BookItem> _shelf = const [];
  List<BookItem> _listeningShelf = const [];
  List<BookDrive> _drives = const [];
  BookFilters _filters = const BookFilters();
  String? _pendingQuery;
  Timer? _debounce;
  Object? _error;
  BookSort _sort = BookSort.recent;
  BookView _view = BookView.grid;
  int _generation = 0;
  Book? _about;
  BookDetails? _aboutDetails;
  bool _aboutLoading = false;
  Object? _aboutError;
  bool _descriptionExpanded = false;
  int _aboutGeneration = 0;
  Set<String>? _selected;
  List<BookGroup> _authors = const [];
  List<BookGroup> _series = const [];
  List<Book> _noAuthor = const [];
  bool _groupsLoaded = false;
  Object? _groupsError;
  int _groupsGeneration = 0;

  /// The books from the last good listing that match [filters], in [sort]
  /// order.
  List<Book> get books => _books;

  /// What the library is narrowed to.
  BookFilters get filters => _filters;

  /// The drives the library is on, for the drive filter: empty unless it
  /// spans more than one. Taken from the last listing no search or filter
  /// narrowed, so narrowing to one drive's books keeps the choice.
  List<BookDrive> get drives => _drives;

  /// [books] as the package's grid and list draw them, in the same order.
  List<BookItem> get items => _items;

  /// The EPUB and PDF books in progress, most recently read first, at most
  /// [maxShelf]. Empty when none is, and the page leaves the shelf out.
  List<BookItem> get shelf => _shelf;

  /// The audiobooks in progress, most recently listened to first, at most
  /// [maxShelf], for the Continue listening shelf (#4932). Empty when none is.
  List<BookItem> get listeningShelf => _listeningShelf;

  /// The thrown object from the last failed refresh, not its message — the
  /// page decides what it means. Null after a good one.
  Object? get error => _error;

  /// The order the books are in: recently read until the reader picks
  /// another.
  BookSort get sort => _sort;

  /// Whether the books show as a grid of covers or as a list.
  BookView get view => _view;

  /// The [BookItem.id]s of the books picked while selecting; null when
  /// books are not being selected.
  Set<String>? get selectedIds => _selected;

  /// Whether books are being selected.
  bool get selecting => _selected != null;

  /// The library's authors by name, then [unknownAuthorName] when some
  /// books name none.
  List<BookGroupItem> get authors => [
    for (final a in _authors) _groupItem(a),
    if (_noAuthor.isNotEmpty)
      BookGroupItem(
        id: unknownAuthorId,
        name: unknownAuthorName,
        bookCount: _noAuthor.length,
        hasCover: _noAuthor.any((b) => b.hasCover),
      ),
  ];

  /// The library's series by name.
  List<BookGroupItem> get series => [for (final s in _series) _groupItem(s)];

  /// Whether the first authors and series have come, or failed.
  bool get groupsLoaded => _groupsLoaded;

  /// The thrown object from the last failed [refreshGroups]; null after a
  /// good one.
  Object? get groupsError => _groupsError;

  static BookGroupItem _groupItem(BookGroup g) => BookGroupItem(
    id: g.name.toLowerCase(),
    name: g.name,
    bookCount: g.bookCount,
    hasCover: g.hasCover,
  );

  /// The author an item from [authors], or the series one from [series],
  /// stands for, as [kind] says; "Unknown author" is a group with an empty
  /// name and the cover of one of its books. Null when a refresh has since
  /// dropped it.
  BookGroup? groupFor(BookGroupKind kind, BookGroupItem item) {
    if (kind == BookGroupKind.author && item.id == unknownAuthorId) {
      final cover = _noAuthor.where((b) => b.hasCover).firstOrNull;
      return BookGroup(
        name: '',
        bookCount: _noAuthor.length,
        coverPath: cover?.path ?? '',
        coverSerial: cover?.deviceSerial ?? '',
        coverVersion: cover?.coverVersion ?? '',
      );
    }
    final groups = kind == BookGroupKind.author ? _authors : _series;
    return groups.where((g) => _groupItem(g).id == item.id).firstOrNull;
  }

  /// Fetches the authors and the series. A failure keeps the lists it had
  /// and sets [groupsError]; answers that land after a newer ask are dropped.
  Future<void> refreshGroups() async {
    final generation = ++_groupsGeneration;
    try {
      final lists = await Future.wait([listAuthors(), listSeries()]);
      if (generation != _groupsGeneration) return;
      _authors = lists[0];
      _series = lists[1];
      _groupsError = null;
    } catch (e) {
      if (generation != _groupsGeneration) return;
      _groupsError = e;
    }
    _groupsLoaded = true;
    notifyListeners();
  }

  /// The book after [book] in its series among [library]: the one with the
  /// next number up, past any number the library lacks. Null when [book]
  /// has no series or number, or is the last one here.
  static Book? nextInSeries(Book book, Iterable<Book> library) {
    if (book.series.isEmpty || book.seriesIndex <= 0) return null;
    final series = book.series.toLowerCase();
    Book? next;
    for (final b in library) {
      if (b.series.toLowerCase() != series) continue;
      if (b.seriesIndex <= book.seriesIndex) continue;
      if (next == null || b.seriesIndex < next.seriesIndex) next = b;
    }
    return next;
  }

  /// The books picked, in [books] order.
  List<Book> get selectedBooks => [
    for (final b in _books)
      if (_selected?.contains(b.key) ?? false) b,
  ];

  /// Starts selecting, with [first] picked when given.
  void startSelecting([BookItem? first]) {
    _selected = {?first?.id};
    notifyListeners();
  }

  /// Picks [item], or unpicks it when it is picked.
  void toggleSelected(BookItem item) {
    final selected = _selected;
    if (selected == null) return;
    if (!selected.remove(item.id)) selected.add(item.id);
    notifyListeners();
  }

  /// Picks every book showing.
  void selectAll() {
    if (_selected == null) return;
    _selected = {for (final i in _items) i.id};
    notifyListeners();
  }

  /// Unpicks every book but keeps selecting.
  void deselectAll() {
    if (_selected == null) return;
    _selected = {};
    notifyListeners();
  }

  /// Stops selecting.
  void stopSelecting() {
    _selected = null;
    notifyListeners();
  }

  /// The book About this book is showing; null when it is closed.
  Book? get about => _about;

  /// [about] as the package's `QuarkBookDetails` shows it, with its details
  /// once they have come; null when it is closed.
  BookDetailsItem? get aboutItem {
    final b = _about;
    if (b == null) return null;
    final d = _aboutDetails;
    return BookDetailsItem(
      id: b.key,
      title: b.displayTitle,
      authors: b.authors,
      series: b.series,
      seriesNumber: b.seriesIndex,
      description: d?.description ?? '',
      publisher: d?.publisher ?? '',
      published: d?.published ?? '',
      language: d == null || d.language.isEmpty
          ? ''
          : languageName(d.language.toLowerCase()),
      pageCount: d?.pageCount ?? 0,
      isPdf: b.isPdf,
      isAudiobook: b.isAudiobook,
      size: b.size,
      drive: b.deviceName.isNotEmpty
          ? b.deviceName
          : b.deviceSerial.isEmpty
          ? builtInName
          : unnamedDriveName,
      folder: b.folder,
      progress: b.progress,
      finished: b.finished,
      startedAt: d?.startedAt,
      finishedAt: d?.finishedAt,
      offlineState: _offlineBooks.isSupported && !b.isAudiobook
          ? _offlineBooks.stateFor(b.key)
          : null,
    );
  }

  /// [about] as the grid and the menu know it, for marking it from the sheet.
  BookItem? get aboutBook => _about == null ? null : _itemFor(_about!);

  /// Whether the signed-in reader can correct [about]'s details.
  bool get canEditAbout => _aboutDetails?.canEdit ?? false;

  /// The names of the authors in the library, for Edit details to suggest.
  List<String> get authorNames => [for (final a in _authors) a.name];

  /// The names of the series in the library, for Edit details to suggest.
  List<String> get seriesNames => [for (final s in _series) s.name];

  /// Whether [about]'s details are on their way.
  bool get aboutLoading => _aboutLoading;

  /// The thrown object from fetching [about]'s details; null when they came.
  Object? get aboutError => _aboutError;

  /// Whether [about]'s long description shows whole.
  bool get descriptionExpanded => _descriptionExpanded;

  /// The book an item from [items], or [aboutBook], stands for, or null when
  /// a refresh has since dropped it. The book About is showing stays even
  /// when a filter hides it from [books].
  Book? bookFor(BookItem item) {
    for (final b in _books) {
      if (b.key == item.id) return b;
    }
    for (final b in _recentBooks) {
      if (b.key == item.id) return b;
    }
    return _about?.key == item.id ? _about : null;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _prefs = prefs;
      _sort = BookSort.parse(prefs.getString(sortPrefKey)) ?? _sort;
      _view = BookView.parse(prefs.getString(viewPrefKey)) ?? _view;
    } catch (_) {
      // Unreadable preferences leave the defaults; the books still load.
    }
    notifyListeners();
  }

  /// Fetches the listing again, in [sort] order, narrowed by [filters]. A
  /// listing that lands after a newer one began is dropped.
  Future<void> refresh() async {
    await _loaded;
    final generation = ++_generation;
    final sort = _sort;
    final filters = _filters;
    try {
      final rawBooks = await listBooks(sort, filters);
      final rawRecent = filters.isActive
          ? const <RecentReading>[]
          : await _fetchRecent();
      final books = await _named(rawBooks);
      if (generation != _generation) return;
      _listing = books;
      final listedKeys = {for (final b in books) b.key};
      _recentBooks = [
        for (final r in rawRecent)
          if (r.relPath.isNotEmpty &&
              !r.finished &&
              r.updatedAt != null &&
              !listedKeys.contains(_bookFromRecent(r).key))
            _bookFromRecent(r),
      ];
      if (!filters.narrowsListing) {
        _noAuthor = [
          for (final b in books)
            if (b.authors.isEmpty) b,
        ];
        final names = {for (final b in books) b.driveId: b.deviceName};
        _drives = names.length < 2
            ? const []
            : [
                for (final e in names.entries)
                  BookDrive(id: e.key, name: e.value),
              ];
      }
      _apply();
      _error = null;
      _offlineMode = false;
    } catch (e) {
      if (generation != _generation) return;
      if (_offlineBooks.isSupported && isQuarkUnreachableError(e)) {
        await _refreshOffline(generation: generation);
        return;
      }
      _error = e;
    }
    notifyListeners();
  }

  Future<void> _refreshOffline({int? generation}) async {
    final saved = await _offlineBooks.offlineLibraryBooks();
    if ((generation != null && generation != _generation) || isDisposed) return;
    _offlineMode = true;
    _error = null;
    _listing = _filterAndSortOffline(saved, _filters, _sort);
    _recentBooks = const [];
    _noAuthor = [
      for (final b in saved)
        if (b.authors.isEmpty) b,
    ];
    final names = {for (final b in saved) b.driveId: b.deviceName};
    _drives = names.length < 2
        ? const []
        : [
            for (final e in names.entries)
              BookDrive(
                id: e.key,
                name: e.value.isNotEmpty
                    ? e.value
                    : (e.key == 'internal' ? builtInName : unnamedDriveName),
              ),
          ];
    _apply();
    notifyListeners();
  }

  static List<Book> _filterAndSortOffline(
    List<Book> saved,
    BookFilters filters,
    BookSort sort,
  ) {
    final q = filters.query.trim().toLowerCase();
    final filtered = [
      for (final b in saved)
        if (_matchesOfflineFilters(b, q, filters)) b,
    ];
    filtered.sort(
      (a, b) => switch (sort) {
        BookSort.recent =>
          (b.lastRead ?? DateTime.fromMillisecondsSinceEpoch(0)).compareTo(
            a.lastRead ?? DateTime.fromMillisecondsSinceEpoch(0),
          ),
        BookSort.title => a.displayTitle.toLowerCase().compareTo(
          b.displayTitle.toLowerCase(),
        ),
        BookSort.author =>
          (a.authors.isEmpty ? '' : a.authors.first).toLowerCase().compareTo(
            (b.authors.isEmpty ? '' : b.authors.first).toLowerCase(),
          ),
        BookSort.added => a.displayTitle.toLowerCase().compareTo(
          b.displayTitle.toLowerCase(),
        ),
      },
    );
    return filtered;
  }

  static bool _matchesOfflineFilters(Book b, String q, BookFilters filters) {
    if (q.isNotEmpty) {
      final matchesTitle = b.displayTitle.toLowerCase().contains(q);
      final matchesAuthor = b.authors.any((a) => a.toLowerCase().contains(q));
      final matchesSeries = b.series.toLowerCase().contains(q);
      if (!matchesTitle && !matchesAuthor && !matchesSeries) return false;
    }
    switch (filters.status) {
      case BookStatusFilter.all:
        break;
      case BookStatusFilter.unread:
        if (b.finished || b.progress > 0 || b.lastRead != null) return false;
      case BookStatusFilter.reading:
        if (b.finished || (b.progress <= 0 && b.lastRead == null)) return false;
      case BookStatusFilter.finished:
        if (!b.finished) return false;
    }
    switch (filters.kind) {
      case BookKindFilter.all:
        break;
      case BookKindFilter.epub:
        if (b.isPdf || b.isComic || b.isAudiobook) return false;
      case BookKindFilter.pdf:
        if (!b.isPdf) return false;
      case BookKindFilter.cbz:
        if (!b.isComic) return false;
      case BookKindFilter.audiobook:
        if (!b.isAudiobook) return false;
    }
    return true;
  }

  /// [_listing] narrowed to [filters]' drive and [filters.savedOnly], and the
  /// shelf when nothing narrows it. [about] takes the listing's newer copy of
  /// its book.
  void _apply() {
    final about = _about;
    if (about != null) {
      for (final b in _listing) {
        if (b.key == about.key) _about = b;
      }
    }
    final drive = _filters.drive;
    final savedOnly = _filters.savedOnly && _offlineBooks.isSupported;
    _books = [
      for (final b in _listing)
        if ((drive == null || b.driveId == drive) &&
            (!savedOnly ||
                _offlineBooks.isSaved(b.path, serial: b.deviceSerial)))
          b,
    ];
    _items = [for (final b in _books) _itemFor(b)];
    if (_filters.isActive) {
      _shelf = const [];
      _listeningShelf = const [];
      return;
    }
    List<BookItem> recentShelf(
      Iterable<Book> source,
      bool Function(Book b) test,
    ) {
      final matches = [
        for (final b in source)
          if (b.inProgress && test(b)) b,
      ]..sort((a, b) => b.lastRead!.compareTo(a.lastRead!));
      return [for (final b in matches.take(maxShelf)) _itemFor(b)];
    }

    _shelf = recentShelf([..._books, ..._recentBooks], (b) => !b.isAudiobook);
    _listeningShelf = recentShelf(_books, (b) => b.isAudiobook);
  }

  Future<List<RecentReading>> _fetchRecent() async {
    try {
      return await listRecent();
    } catch (_) {
      return const [];
    }
  }

  static Book _bookFromRecent(RecentReading r) {
    final name = r.name.isNotEmpty ? r.name : r.relPath.split('/').last;
    final dot = name.lastIndexOf('.');
    final title = dot > 0 ? name.substring(0, dot) : name;
    return Book(
      path: r.relPath,
      fileName: name,
      deviceSerial: r.deviceSerial,
      title: title,
      format: name.toLowerCase().endsWith('.txt') ? 'txt' : '',
      progress: r.progress,
      finished: r.finished,
      lastRead: r.updatedAt,
    );
  }

  /// Searches for [text] once typing has paused for [searchDebounce]; each
  /// keystroke restarts the wait.
  void setQuery(String text) {
    final query = text.trim();
    _debounce?.cancel();
    if (query == _filters.query) {
      _pendingQuery = null;
      return;
    }
    _pendingQuery = query;
    _debounce = Timer(searchDebounce, () => _setFilters(_filters));
  }

  /// Keeps the books in the reading state [status].
  Future<void> setStatus(BookStatusFilter status) =>
      _setFilters(_filters.copyWith(status: status));

  /// Keeps the books of [kind].
  Future<void> setKind(BookKindFilter kind) =>
      _setFilters(_filters.copyWith(kind: kind));

  /// Keeps the books on the drive [drive], a [Book.driveId], or every
  /// drive's when null. Narrows the listing already here; asks for none.
  void setDrive(String? drive) {
    if (drive == _filters.drive) return;
    _filters = _filters.copyWith(drive: () => drive);
    _apply();
    notifyListeners();
  }

  /// Toggles showing only books saved on this device (#4920).
  void setSavedOnly(bool savedOnly) {
    if (savedOnly == _filters.savedOnly) return;
    _filters = _filters.copyWith(savedOnly: savedOnly);
    _apply();
    notifyListeners();
  }

  /// Clears the search and every filter, and fetches the whole library.
  Future<void> clearFilters() {
    _pendingQuery = null;
    return _setFilters(const BookFilters());
  }

  /// Sets [filters], with any search still waiting, and fetches the books
  /// again.
  Future<void> _setFilters(BookFilters filters) async {
    _debounce?.cancel();
    final pending = _pendingQuery;
    _pendingQuery = null;
    _filters = pending == null ? filters : filters.copyWith(query: pending);
    notifyListeners();
    await refresh();
  }

  @override
  void dispose() {
    _offlineBooks.removeListener(_onOfflineBooksChanged);
    _debounce?.cancel();
    _resultsSub?.cancel();
    _addReports.close();
    super.dispose();
  }

  /// One sentence each time books [addBooks] sent have all landed, or some
  /// failed: how many were added, or from [Errors] what went wrong.
  Stream<String> get addReports => _addReports.stream;

  /// [items], dropped on the page, as files to send: a dropped folder's
  /// files keep the folders they were in.
  List<PendingUpload> filesFromDrop(List<DropItem> items) =>
      flattenDroppedItems(
        items,
        // Reached only below the chunking threshold; a larger file goes out
        // a slice at a time and is never read whole (#1629).
        buildUpload: (file, name) async {
          final bytes = await readDroppedFileBytes(file);
          if (bytes == null || bytes.isEmpty) return null;
          return http.MultipartFile.fromBytes('files', bytes, filename: name);
        },
        openChunkSource: openDroppedFileChunkSource,
      ).uploads;

  /// Adds the books among [files] to the [BooksConfig.folderName] folder,
  /// and turns the rest away. For an admin the folder is at the top of a
  /// drive, and with more than one drive [chooseDrive] picks which, starting
  /// on built-in storage; null when the person closed it. Anyone else may
  /// write only their home, which is on built-in storage alone, so their
  /// folder is `users/<name>/Books` there and no drive is asked for (#5130).
  /// Throws when the drives cannot be listed or the folder cannot be made;
  /// nothing is sent then.
  Future<AddBooksOutcome?> addBooks(
    List<PendingUpload> files, {
    required ChooseDriveFn chooseDrive,
  }) async {
    final books = [
      for (final f in files)
        if (BooksConfig.isBook(f.name)) f,
    ];
    final refused = files.length - books.length;
    if (books.isEmpty) return (added: 0, refused: refused);
    final isAdmin = _isAdmin();
    final parent = landingPath(isAdmin: isAdmin, username: _currentUsername());
    final serial = !isAdmin
        ? ''
        : await resolveUploadSerial(
            listDevices: listUploadDrives,
            chooseDevice: true,
            pick: (targets, initial, notice) => chooseDrive(
              targets,
              targets.firstWhere(
                (t) => t.serial.isEmpty && t.unavailableReason == null,
                orElse: () => initial,
              ),
              notice,
            ),
          );
    if (serial == null) return null;
    await createFolder(
      parent,
      BooksConfig.folderName,
      serial: serialOrNull(serial),
    );
    _resultsSub ??= _uploadResults.listen(_onUploadResult);
    _adding = true;
    enqueueUploads(
      uploads: books,
      uploadPath: joinPath(parent, BooksConfig.folderName),
      serial: serialOrNull(serial),
    );
    return (added: books.length, refused: refused);
  }

  void _onUploadResult(UploadBatchResult result) {
    if (!_adding) return;
    _adding = false;
    _addReports.add(addReport(result));
  }

  /// What to say once a run with books in it is over.
  static String addReport(UploadBatchResult result) {
    final notAdded = result.total - result.succeeded - result.declined;
    if (notAdded > 0) {
      return Errors.booksNotAdded(
        failed: notAdded,
        total: result.total,
        reason: result.firstError,
      );
    }
    final added = result.succeeded;
    if (added == 0) return 'No books were added.';
    return added == 1 ? 'Added 1 book.' : 'Added $added books.';
  }

  /// Puts the books in [sort] order, remembers it, and fetches them again.
  Future<void> setSort(BookSort sort) async {
    await _loaded;
    if (sort == _sort) return;
    _sort = sort;
    notifyListeners();
    await _prefs?.setString(sortPrefKey, sort.id);
    await refresh();
  }

  /// Marks the book [item] stands for finished, which takes it off [shelf],
  /// and fetches the books again. Throws when the Quark refuses.
  Future<void> markFinished(BookItem item) => _setFinished(item, true);

  /// Marks the book [item] stands for unread, forgetting the reader's place
  /// in it, and fetches the books again. Throws when the Quark refuses.
  Future<void> markUnread(BookItem item) => _setFinished(item, false);

  Future<void> _setFinished(BookItem item, bool finished) async {
    final book = bookFor(item);
    if (book == null) return;
    await setFinished(book, finished: finished);
    await refresh();
    if (_about?.key == book.key) await _loadAbout();
  }

  /// Shows the book [item] stands for in About this book, and fetches its
  /// details.
  Future<void> openAbout(BookItem item) async {
    final book = bookFor(item);
    if (book == null) return;
    _about = book;
    _aboutDetails = null;
    _descriptionExpanded = false;
    await _loadAbout();
  }

  /// Corrects [book]'s details to [value] for everyone, and fetches the
  /// library again. Throws when the Quark refuses.
  Future<void> saveAboutEdit(Book book, BookEditValue value) async =>
      _edited(book, await saveEdit(book, value));

  /// Puts [book]'s own details back, and fetches the library again. Throws
  /// when the Quark refuses.
  Future<void> dropAboutEdit(Book book) async =>
      _edited(book, await dropEdit(book));

  /// Makes [picture] the cover of [book] for everyone, and fetches the
  /// library again. Throws when the Quark refuses.
  Future<BookEdit> saveAboutCover(Book book, Uint8List picture) async {
    final edit = await saveCover(book, picture);
    await _edited(book, edit);
    return edit;
  }

  /// Puts [book]'s own cover back, and fetches the library again. Throws when
  /// the Quark refuses.
  Future<BookEdit> dropAboutCover(Book book) async {
    final edit = await dropCover(book);
    await _edited(book, edit);
    return edit;
  }

  static Future<Uint8List?> _pickCoverFile() async {
    final file = await FilePicker.pickFile(type: FileType.image);
    if (file == null) return null;
    if ((await file.length() ?? 0) > BooksConfig.maxCoverBytes) {
      throw ApiException(413, 'pick a cover');
    }
    return file.readAsBytes();
  }

  /// Shows [edit] in About at once, which a refresh would not do for a book
  /// whose new title the search no longer finds.
  Future<void> _edited(Book book, BookEdit edit) async {
    final about = _about;
    if (about != null && about.key == book.key) {
      _about = about.withEdit(edit);
      notifyListeners();
    }
    await Future.wait([refresh(), refreshGroups()]);
  }

  /// Closes About this book; details still on their way are dropped.
  void closeAbout() {
    _aboutGeneration++;
    _about = null;
    _aboutDetails = null;
    _aboutError = null;
    _aboutLoading = false;
    notifyListeners();
  }

  /// Shows [about]'s long description whole, or folds it again.
  void toggleDescription() {
    _descriptionExpanded = !_descriptionExpanded;
    notifyListeners();
  }

  /// Fetches [about]'s details. An answer that lands after the sheet closed
  /// or moved to another book is dropped.
  Future<void> _loadAbout() async {
    final book = _about;
    if (book == null) return;
    final generation = ++_aboutGeneration;
    _aboutLoading = true;
    _aboutError = null;
    notifyListeners();
    try {
      final details = await getDetails(book);
      if (generation != _aboutGeneration) return;
      _aboutDetails = details;
    } catch (e) {
      if (generation != _aboutGeneration) return;
      _aboutError = e;
    }
    _aboutLoading = false;
    notifyListeners();
  }

  /// Shows the books as [view] and remembers it.
  Future<void> setView(BookView view) async {
    await _loaded;
    if (view == _view) return;
    _view = view;
    notifyListeners();
    await _prefs?.setString(viewPrefKey, view.id);
  }

  BookItem _itemFor(Book b) => BookItem(
    id: b.key,
    title: b.displayTitle,
    author: b.authors.join(', '),
    isPdf: b.isPdf,
    isAudiobook: b.isAudiobook,
    hasCover: b.hasCover,
    progress: b.progress,
    finished: b.finished,
    drive: b.deviceName,
    offlineState: _offlineBooks.isSupported && !b.isAudiobook
        ? _offlineBooks.stateFor(b.key)
        : null,
  );

  /// [b] as the package's grid and list draw it.
  static BookItem itemFor(Book b) => BookItem(
    id: b.key,
    title: b.displayTitle,
    author: b.authors.join(', '),
    isPdf: b.isPdf,
    isAudiobook: b.isAudiobook,
    hasCover: b.hasCover,
    progress: b.progress,
    finished: b.finished,
    drive: b.deviceName,
  );

  /// [books] with their drive named, when they span more than one drive.
  /// A failed drive lookup still names the internal drive and calls the
  /// rest [unnamedDriveName]; it never fails the listing.
  Future<List<Book>> _named(List<Book> books) async {
    if ({for (final b in books) b.deviceSerial}.length < 2) return books;
    var names = const <String, String>{};
    try {
      names = {
        for (final d in await listDrives())
          if (d.serial.isNotEmpty && d.name.isNotEmpty) d.serial: d.name,
      };
    } catch (_) {}
    return [
      for (final b in books)
        b.onDrive(
          b.deviceSerial.isEmpty
              ? builtInName
              : names[b.deviceSerial] ?? unnamedDriveName,
        ),
    ];
  }
}

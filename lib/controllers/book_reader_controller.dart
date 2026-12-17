import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_filters.dart';
import 'package:material_ui/material_ui.dart' show Color, TimeOfDay;
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/book_reader_service.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Reads a book's manifest; [BookReaderService.manifest] by default.
typedef LoadBookManifestFn =
    Future<BookManifest> Function(String path, {String? serial});

/// Reads one chapter's blocks; [BookReaderService.chapter] by default.
typedef LoadBookChapterFn =
    Future<List<QuarkDocumentBlock>> Function(
      String path,
      int index, {
      String? serial,
    });

/// Reads the reader's place in a book; [ReadingStateService.get] by default.
typedef LoadReadingStateFn =
    Future<ReadingState> Function(String relPath, {String? serial});

/// Saves the reader's place in a book; [ReadingStateService.save] by
/// default.
typedef SaveReadingStateFn =
    Future<ReadingState> Function(
      String relPath, {
      String? serial,
      required String locator,
      required double progress,
    });

/// Reads the person's reader settings; [AppSettings.readerSettings] by
/// default.
typedef LoadReaderSettingsFn = ReaderSettings? Function();

/// Keeps the person's reader settings, null to forget them;
/// [AppSettings.setReaderSettings] by default.
typedef SaveReaderSettingsFn = Future<void> Function(ReaderSettings? settings);

/// Loads a bundled book font's faces, or only its upright regular when
/// `regularOnly`; [BookFonts.load] by default.
typedef LoadBookFontFn =
    Future<void> Function(BookFont font, {bool regularOnly});

/// State behind the book reader for the EPUB at [path] (#4842): the
/// manifest, the chapters on or near the screen, where the reader opened,
/// and whether it is loading or failed.
///
/// [load] reads the manifest and the reader's saved place together, so the
/// first page shown is the one they left off on. Chapters are fetched when
/// [keepChapters] says the view needs them and kept in a small cache:
/// those on or next to the screen and up to [BookReaderConfig.keptChapters]
/// more, the least recently needed released first.
///
/// [savePosition] saves the place once the reader has rested on it for
/// [saveDelay], and [dispose] saves a place still waiting. Every service
/// call is a parameter, so a test passes fakes.
///
/// The "Text and page" panel (#4853) is here too: whether it is open, and
/// the person's [readerSettings], which turn into the page's [readerStyle].
/// Until they pick something, the text size follows [systemTextScale].
///
/// Once the last chapter is needed, the library is asked once for [next]:
/// the next book in this one's series (#4893), which the end of the book
/// offers. A library that cannot be read leaves [next] null; the book
/// still ends.
///
/// The page color (#4859) is [readerPalette]. With Dark at night on, a timer
/// wakes the page when the night starts or ends by [clock].
///
/// Moving around the book (#4846) goes through [view]: the table of
/// [contents], the scrubber's [goToFraction] and [goToChapter], and a link
/// inside the book. Each jump remembers where the reader was, so [goBack]
/// returns there. The way back is forgotten when it is dismissed or once the
/// reader reads on [BookReaderConfig.readOnCharacters] from where they
/// landed.
///
/// Book fonts (#4854) load on first use: the chosen one before the book
/// first shows, so it does not open in a stand-in font, and every font's
/// regular face when the panel opens, so the Font section can draw each name
/// in its own face.
class BookReaderController extends ChangeNotifier with SafeNotifier {
  BookReaderController({
    required this.path,
    this.serial,
    this.loadManifest = BookReaderService.manifest,
    this.loadChapter = BookReaderService.chapter,
    this.loadReadingState = ReadingStateService.get,
    this.saveReadingState = ReadingStateService.save,
    this.loadReaderSettings = _storedReaderSettings,
    this.saveReaderSettings = _storeReaderSettings,
    this.listBooks = BooksService.list,
    this.loadFont = BookFonts.load,
    this.saveDelay = BookReaderConfig.saveDelay,
    this.clock = DateTime.now,
    QuarkBookViewController? view,
  }) : view = view ?? QuarkBookViewController();

  static ReaderSettings? _storedReaderSettings() =>
      AppSettings.instance.readerSettings;

  static Future<void> _storeReaderSettings(ReaderSettings? settings) =>
      AppSettings.instance.setReaderSettings(settings);

  /// The book's files-relative path.
  final String path;

  /// The drive the book is on, null for the internal drive.
  final String? serial;

  final LoadBookManifestFn loadManifest;
  final LoadBookChapterFn loadChapter;
  final LoadReadingStateFn loadReadingState;
  final SaveReadingStateFn saveReadingState;
  final LoadReaderSettingsFn loadReaderSettings;
  final SaveReaderSettingsFn saveReaderSettings;
  final ListBooksFn listBooks;
  final LoadBookFontFn loadFont;

  /// How long the reader rests on a place before it is saved.
  final Duration saveDelay;

  /// The device's clock, which Dark at night follows; a test passes its own.
  final DateTime Function() clock;

  /// Moves the book's view; the page hands it to `QuarkBookView`.
  final QuarkBookViewController view;

  BookManifest? _manifest;
  BookLocator? _startLocator;
  bool _isLoading = true;
  Object? _error;
  int _generation = 0;

  // Loaded chapters, least recently needed first.
  // A map literal is a LinkedHashMap, so its keys run in insertion order.
  final _chapters = <int, List<QuarkDocumentBlock>>{};
  final _failed = <int, Object>{};
  final _fetching = <int>{};
  (int, int)? _window;

  Timer? _saveTimer;
  BookLocator? _pending;
  BookLocator? _saved;
  bool _askedNext = false;
  Book? _book;
  Book? _next;

  late ReaderSettings? _chosen = loadReaderSettings();
  Timer? _nightTimer;
  _Panel _panel = _Panel.none;

  // Where the reader is, as the view last said or a jump put them.
  BookLocator? _here;
  // Where each jump left from, the latest last, and where the latest landed.
  final _history = <BookLocator>[];
  BookLocator? _landing;
  List<String>? _chapterNames;

  /// The device's own text size, as a multiple of the standard size. The
  /// page keeps it current; it sets where the text size starts until the
  /// person picks one.
  double systemTextScale = 1;

  /// Whether the "Text and page" panel is open.
  bool get settingsOpen => _panel == _Panel.settings;

  /// Whether the table of contents is open.
  bool get contentsOpen => _panel == _Panel.contents;

  /// How the person likes their books to look: what they picked, or the
  /// starting settings for [systemTextScale].
  ReaderSettings get readerSettings =>
      _chosen ?? ReaderSettings.startingAt(systemTextScale);

  /// The page style for [readerSettings].
  BookReaderStyle get readerStyle => bookReaderStyleFor(readerSettings);

  /// The palette the page is drawn in now, out of [palettes]; null to match
  /// the app.
  QuarkReaderPalette? readerPalette(QuarkReaderPalettes palettes) =>
      readerSettings.paletteAt(clock(), palettes);

  /// Opens the "Text and page" panel, or closes it when it is open. Opening
  /// it loads every font's regular face for the Font section.
  void toggleSettings() {
    _toggle(_Panel.settings);
    if (!settingsOpen) return;
    for (final font in ReaderConfig.fonts) {
      unawaited(_loadFont(font, regularOnly: true));
    }
  }

  /// Closes the "Text and page" panel.
  void closeSettings() => _close(_Panel.settings);

  /// Opens the table of contents, or closes it when it is open.
  void toggleContents() => _toggle(_Panel.contents);

  /// Closes the table of contents.
  void closeContents() => _close(_Panel.contents);

  // One panel at a time: opening one closes the other.
  void _toggle(_Panel panel) {
    _panel = _panel == panel ? _Panel.none : panel;
    notifyListeners();
  }

  void _close(_Panel panel) {
    if (_panel != panel) return;
    _panel = _Panel.none;
    notifyListeners();
  }

  /// Sets the text size to step [step] of [ReaderConfig.textSizes].
  void setTextSizeStep(int step) => _choose(
    readerSettings.copyWith(
      textSize: ReaderConfig
          .textSizes[step.clamp(0, ReaderConfig.textSizes.length - 1)],
    ),
  );

  /// Sets the boldness to step [step] of [ReaderConfig.weights].
  void setWeightStep(int step) => _choose(
    readerSettings.copyWith(
      weight:
          ReaderConfig.weights[step.clamp(0, ReaderConfig.weights.length - 1)],
    ),
  );

  /// Sets the page color to the palette [id], [QuarkReaderPalette.customId],
  /// or null to match the app. Dark or Black also becomes the night color.
  void setPageColor(String? id) => _choose(
    readerSettings.copyWith(
      pageColor: () => id,
      nightColor: ReaderConfig.nightColors.contains(id) ? id : null,
    ),
  );

  /// Sets the page color of the person's own palette.
  void setCustomPage(Color color) =>
      _choose(readerSettings.copyWith(customPage: color));

  /// Sets the text color of the person's own palette.
  void setCustomText(Color color) =>
      _choose(readerSettings.copyWith(customText: color));

  /// Turns Dark at night on or off.
  void setDarkAtNight(bool on) =>
      _choose(readerSettings.copyWith(darkAtNight: on));

  /// Sets when the night starts.
  void setNightStart(TimeOfDay time) => _choose(
    readerSettings.copyWith(nightStart: time.hour * 60 + time.minute),
  );

  /// Sets when the night ends.
  void setNightEnd(TimeOfDay time) =>
      _choose(readerSettings.copyWith(nightEnd: time.hour * 60 + time.minute));

  /// Turns dimming pictures on dark pages on or off.
  void setDimPictures(bool on) =>
      _choose(readerSettings.copyWith(dimPictures: on));

  /// Sets the font books are drawn in. The page shows it at once and its
  /// bold and italic faces arrive as they load.
  void setFont(BookFont font) => _choose(readerSettings.copyWith(font: font));

  /// Forgets what the person picked, so the page looks as it did the first
  /// time: the default font and boldness, and the text size of
  /// [systemTextScale].
  void resetReaderSettings() {
    _chosen = null;
    _scheduleNight();
    notifyListeners();
    unawaited(saveReaderSettings(null));
    unawaited(_loadFont(readerSettings.font));
  }

  void _choose(ReaderSettings settings) {
    if (_chosen == settings) return;
    _chosen = settings;
    _scheduleNight();
    notifyListeners();
    unawaited(saveReaderSettings(settings));
    unawaited(_loadFont(settings.font));
  }

  /// Wakes the page when the night next starts or ends, then again after.
  void _scheduleNight() {
    _nightTimer?.cancel();
    final now = clock();
    final next = readerSettings.nextChangeAfter(now);
    if (next == null) return;
    _nightTimer = Timer(next.difference(now), () {
      _scheduleNight();
      notifyListeners();
    });
  }

  // A font that will not load leaves its text in a stand-in font, which is
  // still readable, so the failure goes no further.
  Future<void> _loadFont(BookFont font, {bool regularOnly = false}) =>
      loadFont(font, regularOnly: regularOnly).catchError((Object _) {});

  /// The book's manifest, once read.
  BookManifest? get manifest => _manifest;

  /// The title to show: the book's own, or its file name without the
  /// extension when it names none.
  String get title {
    final own = _manifest?.title ?? '';
    if (own.isNotEmpty) return own;
    final name = path.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// Why the book's pages cannot be shown, or null when they can: what the
  /// manifest says, or a book the Quark would not open at all, such as a
  /// damaged one.
  BookRefusalCode? get refusal => switch (_error) {
    final BookRefusal refused => refused.code,
    _ => _manifest?.unreadable,
  };

  /// Where the reader opens: their saved place, or null for the start.
  BookLocator? get startLocator => _startLocator;

  /// Whether the book is still being opened.
  bool get isLoading => _isLoading;

  /// What opening the book failed with, null once it has worked. The page
  /// turns it into a sentence.
  Object? get error => _error;

  /// This book as the library lists it, once the end of the book asked for
  /// [next]; null before, or when the library does not have it.
  Book? get book => _book;

  /// The next book in this one's series, once the reader is near the end;
  /// null when there is none.
  Book? get next => _next;

  /// The number of chapters in reading order; 0 until the manifest is read.
  int get chapterCount => _manifest?.chapterCount ?? 0;

  /// The blocks of the chapter at [index], or null while it is not loaded.
  List<QuarkDocumentBlock>? blocksOf(int index) => _chapters[index];

  /// What loading the chapter at [index] failed with, or null.
  Object? chapterError(int index) => _failed[index];

  /// The book's table of contents; empty when it has none.
  List<BookContentsEntry> get contents => _manifest?.contents ?? const [];

  /// The chapter the reader is in.
  int get currentChapter => (_here ?? _startLocator)?.chapter ?? 0;

  /// How far through the book the reader is, from 0 to 1.
  double get progress => progressAt(_here ?? _startLocator ?? _bookStart);

  static const _bookStart = BookLocator(chapter: 0);

  /// Where each chapter starts, from 0 to 1, measured in the chapters'
  /// sizes; evenly spaced when the book gives no sizes.
  List<double> get chapterStarts {
    final sizes = _manifest?.chapterSizes ?? const <int>[];
    final total = sizes.fold<int>(0, (sum, size) => sum + size);
    final starts = <double>[];
    var before = 0;
    for (final (index, size) in sizes.indexed) {
      starts.add(total <= 0 ? index / sizes.length : before / total);
      before += size;
    }
    return starts;
  }

  /// A name for each chapter, for the scrubber and the way back: the title
  /// of the contents entry it falls under, "Beginning" before the first
  /// entry, and "Chapter n" in a book without contents.
  List<String> get chapterNames => _chapterNames ??= () {
    final flat = BookContentsEntry.flatten(contents);
    return [
      for (var chapter = 0; chapter < chapterCount; chapter++)
        switch (BookContentsEntry.currentIn(flat, chapter)) {
          final index? when flat[index].entry.title.isNotEmpty =>
            flat[index].entry.title,
          null when flat.isNotEmpty => 'Beginning',
          _ => 'Chapter ${chapter + 1}',
        },
    ];
  }();

  /// The name of the chapter a jump would return to, or null when there is
  /// no way back.
  String? get backChapterName {
    final back = _history.lastOrNull;
    if (back == null) return null;
    final names = chapterNames;
    return back.chapter < names.length ? names[back.chapter] : null;
  }

  /// Whether a jump can be undone with [goBack].
  bool get canGoBack => _history.isNotEmpty;

  /// Goes to [entry] of the table of contents and closes it.
  Future<void> goToEntry(BookContentsEntry entry) async {
    _close(_Panel.contents);
    if (entry.chapter < 0 || entry.chapter >= chapterCount) return;
    await _jump(() => _locate(entry.chapter, entry.anchor));
  }

  /// Follows a link inside the book to the place it points at.
  Future<void> followLink(QuarkDocumentLocator target) async {
    if (target.spine < 0 || target.spine >= chapterCount) return;
    await _jump(() => _locate(target.spine, target.anchor));
  }

  /// Goes to the start of the chapter at [index].
  Future<void> goToChapter(int index) async {
    if (index < 0 || index >= chapterCount) return;
    await _jump(() async => BookLocator(chapter: index));
  }

  /// Goes to [fraction] of the way through the book, from 0 to 1: the
  /// chapter it falls in, and the block that far into that chapter.
  Future<void> goToFraction(double fraction) async {
    final starts = chapterStarts;
    if (starts.isEmpty) return;
    final at = fraction.clamp(0.0, 1.0);
    var chapter = 0;
    for (final (index, start) in starts.indexed) {
      if (start <= at) chapter = index;
    }
    final end = chapter + 1 < starts.length ? starts[chapter + 1] : 1.0;
    final share = end > starts[chapter]
        ? (at - starts[chapter]) / (end - starts[chapter])
        : 0.0;
    await _jump(() async {
      final blocks = await _blocksFor(chapter);
      final count = blocks?.length ?? 0;
      return BookLocator(
        chapter: chapter,
        block: math.max(0, math.min(count - 1, (share * count).floor())),
      );
    });
  }

  /// Returns to where the reader was before the latest jump.
  void goBack() {
    if (_history.isEmpty) return;
    final back = _history.removeLast();
    _landing = _history.isEmpty ? null : back;
    _here = back;
    view.jumpTo(back);
    notifyListeners();
  }

  /// Forgets every jump, so there is no way back to offer.
  void forgetJumps() {
    if (_history.isEmpty) return;
    _history.clear();
    _landing = null;
    notifyListeners();
  }

  /// Moves the view to where [target] resolves, remembering where the reader
  /// was so [goBack] can return there.
  Future<void> _jump(Future<BookLocator> Function() target) async {
    final generation = _generation;
    final from = _here ?? _startLocator ?? _bookStart;
    final to = await target();
    if (generation != _generation) return;
    _history.add(from);
    if (_history.length > BookReaderConfig.keptJumps) _history.removeAt(0);
    _landing = to;
    _here = to;
    view.jumpTo(to);
    notifyListeners();
  }

  /// The block of [chapter] holding the element [anchor], or the chapter's
  /// start when there is no anchor or it cannot be found.
  Future<BookLocator> _locate(int chapter, String anchor) async {
    if (anchor.isEmpty) return BookLocator(chapter: chapter);
    final blocks = await _blocksFor(chapter) ?? const <QuarkDocumentBlock>[];
    final block = blocks.indexWhere((b) => b.anchors.contains(anchor));
    return BookLocator(chapter: chapter, block: math.max(0, block));
  }

  /// The blocks of [chapter], fetched if they are not loaded; null when
  /// fetching fails.
  Future<List<QuarkDocumentBlock>?> _blocksFor(int chapter) async {
    final loaded = _chapters[chapter];
    if (loaded != null) return loaded;
    final generation = _generation;
    try {
      final blocks = await loadChapter(path, chapter, serial: serial);
      // Kept, so the view finds the chapter it is about to show loaded.
      if (generation == _generation) {
        _chapters[chapter] = blocks;
        _release();
      }
      return blocks;
    } catch (_) {
      return null;
    }
  }

  /// How many characters lie between [a] and [b], or null when a chapter
  /// between them is not loaded.
  int? _charactersBetween(BookLocator a, BookLocator b) {
    final (
      from,
      to,
    ) = a.chapter < b.chapter || (a.chapter == b.chapter && a.block <= b.block)
        ? (a, b)
        : (b, a);
    var total = 0;
    for (var chapter = from.chapter; chapter <= to.chapter; chapter++) {
      final blocks = _chapters[chapter];
      if (blocks == null) return null;
      final first = chapter == from.chapter ? from.block : 0;
      final last = chapter == to.chapter ? to.block : blocks.length;
      for (var block = first; block < last && block < blocks.length; block++) {
        total += blocks[block].characters;
      }
    }
    return total;
  }

  /// Opens the book: its manifest and the reader's saved place. A place that
  /// cannot be read opens the book at its start rather than failing it.
  Future<void> load() async {
    _scheduleNight();
    final generation = ++_generation;
    _isLoading = true;
    _error = null;
    _chapters.clear();
    _failed.clear();
    _fetching.clear();
    _window = null;
    _askedNext = false;
    notifyListeners();
    // Asked for beside the manifest, not after it; a place that cannot be
    // read is no place.
    final place = loadReadingState(
      path,
      serial: serial,
    ).then<ReadingState?>((state) => state, onError: (Object _) => null);
    final font = _loadFont(readerSettings.font);
    try {
      final manifest = await loadManifest(path, serial: serial);
      final start = (await place)?.bookLocator;
      await font;
      if (generation != _generation) return;
      _manifest = manifest;
      _chapterNames = null;
      _here = null;
      _history.clear();
      _landing = null;
      _startLocator = start != null && start.chapter < manifest.chapterCount
          ? start
          : null;
      _saved = _startLocator;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    _isLoading = false;
    notifyListeners();
  }

  /// The view needs chapters [first] to [last], inclusive: fetches those not
  /// loaded and releases the least recently needed beyond the cache.
  void keepChapters(int first, int last) {
    _window = (first, last);
    for (var index = first; index <= last; index++) {
      final blocks = _chapters.remove(index);
      if (blocks != null) {
        _chapters[index] = blocks;
      } else if (!_failed.containsKey(index)) {
        unawaited(_fetch(index));
      }
    }
    if (_release()) notifyListeners();
    if (chapterCount > 0 && last >= chapterCount - 1) unawaited(_findNext());
  }

  /// Asks the library, once, for this book and the next in its series.
  Future<void> _findNext() async {
    if (_askedNext) return;
    _askedNext = true;
    final generation = _generation;
    try {
      final library = await listBooks(BookSort.title, const BookFilters());
      if (generation != _generation) return;
      final here = serial ?? '';
      _book = library
          .where((b) => b.path == path && b.deviceSerial == here)
          .firstOrNull;
      final book = _book;
      _next = book == null ? null : BooksController.nextInSeries(book, library);
    } catch (e) {
      debugPrint('Finding the next book in the series failed: $e');
      return;
    }
    notifyListeners();
  }

  /// Fetches the chapter at [index] again after it failed.
  void retryChapter(int index) {
    _failed.remove(index);
    notifyListeners();
    unawaited(_fetch(index));
  }

  Future<void> _fetch(int index) async {
    if (_chapters.containsKey(index) || !_fetching.add(index)) return;
    final generation = _generation;
    try {
      final blocks = await loadChapter(path, index, serial: serial);
      if (generation != _generation) return;
      _chapters[index] = blocks;
      _release();
    } catch (e) {
      if (generation != _generation) return;
      _failed[index] = e;
    } finally {
      if (generation == _generation) _fetching.remove(index);
    }
    notifyListeners();
  }

  /// Drops the least recently needed chapters outside the view's window
  /// past [BookReaderConfig.keptChapters]; whether any went.
  bool _release() {
    final window = _window;
    final outside = [
      for (final index in _chapters.keys)
        if (window == null || index < window.$1 || index > window.$2) index,
    ];
    final excess = outside.length - BookReaderConfig.keptChapters;
    outside.take(math.max(0, excess)).forEach(_chapters.remove);
    return excess > 0;
  }

  /// How far through the book [locator] is, from 0 to 1, measured in the
  /// chapters' sizes: whole chapters before it, and its share of its own
  /// chapter's blocks.
  double progressAt(BookLocator locator) {
    final sizes = _manifest?.chapterSizes ?? const <int>[];
    if (sizes.isEmpty || locator.chapter >= sizes.length) return 0;
    final total = sizes.fold<int>(0, (sum, size) => sum + size);
    final blocks = _chapters[locator.chapter]?.length ?? 0;
    final within = blocks > 0 ? locator.block / blocks : 0.0;
    if (total <= 0) return (locator.chapter + within) / sizes.length;
    final before = sizes
        .take(locator.chapter)
        .fold<int>(0, (sum, size) => sum + size);
    return ((before + within * sizes[locator.chapter]) / total).clamp(0.0, 1.0);
  }

  /// The reader is now at [locator]: saves it once they have rested there
  /// for [saveDelay]. The place they opened on is not saved again.
  ///
  /// Reading on far enough from where a jump landed forgets the way back.
  void savePosition(BookLocator locator) {
    _here = locator;
    final landing = _landing;
    final read = landing == null ? null : _charactersBetween(landing, locator);
    if (landing != null &&
        (read == null || read >= BookReaderConfig.readOnCharacters)) {
      _history.clear();
      _landing = null;
    }
    // The contents mark and the scrubber follow the place.
    notifyListeners();
    _saveTimer?.cancel();
    _pending = locator == _saved ? null : locator;
    if (_pending != null) {
      _saveTimer = Timer(saveDelay, () => unawaited(flush()));
    }
  }

  /// Saves a place still waiting for [saveDelay] now. A save that fails is
  /// dropped; the next move saves again.
  Future<void> flush() async {
    _saveTimer?.cancel();
    final locator = _pending;
    _pending = null;
    if (locator == null) return;
    try {
      await saveReadingState(
        path,
        serial: serial,
        locator: ReadingState.encodeBookLocator(locator),
        progress: progressAt(locator),
      );
      _saved = locator;
    } catch (e) {
      debugPrint('Saving the reading place failed: $e');
    }
  }

  @override
  void dispose() {
    // Closing the book saves where it was left.
    unawaited(flush());
    _nightTimer?.cancel();
    _generation++;
    super.dispose();
  }
}

/// The panel open beside the page.
enum _Panel { none, settings, contents }

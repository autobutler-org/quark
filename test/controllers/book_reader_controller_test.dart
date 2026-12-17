import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:material_ui/material_ui.dart' show Color, FontWeight, TimeOfDay;
import 'package:quark/models/book.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

List<QuarkDocumentBlock> _blocks(int count) => [
  for (var i = 0; i < count; i++)
    QuarkDocumentParagraph(
      runs: [QuarkDocumentRun(text: 'Paragraph $i')],
      characters: 11,
    ),
];

/// The reader's state with fake services (#4842): opening at the saved
/// place, chapters fetched on demand and released, and the place saved
/// after a rest and on close.
void main() {
  const manifest = BookManifest(
    title: 'Treasure Island',
    chapterSizes: [100, 300, 600, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  );

  late List<int> fetched;
  late List<({String locator, double progress})> saved;
  late Object? manifestError;
  late Object? stateError;
  late ReadingState state;
  late List<Book> library;
  late int listed;
  late List<String> fontLoads;

  setUp(() {
    library = [];
    listed = 0;
    fontLoads = [];
    fetched = [];
    saved = [];
    manifestError = null;
    stateError = null;
    state = const ReadingState();
  });

  BookReaderController controller({BookManifest book = manifest}) =>
      BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (path, {serial}) async {
          if (manifestError case final error?) throw error;
          return book;
        },
        loadChapter: (path, index, {serial}) async {
          fetched.add(index);
          return _blocks(10);
        },
        loadReadingState: (relPath, {serial}) async {
          if (stateError case final error?) throw error;
          return state;
        },
        saveReadingState:
            (relPath, {serial, required locator, required progress}) async {
              saved.add((locator: locator, progress: progress));
              return ReadingState(locator: locator, progress: progress);
            },
        listBooks: (sort, filters) async {
          listed++;
          return library;
        },
        loadFont: (font, {regularOnly = false}) async =>
            fontLoads.add('${font.name}${regularOnly ? ' regular' : ''}'),
      );

  test('opens at the saved place, with the book\'s title', () async {
    state = ReadingState(
      locator: ReadingState.encodeBookLocator(
        const BookLocator(chapter: 2, block: 5, offset: 3),
      ),
    );
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();

    expect(reader.isLoading, isFalse);
    expect(reader.error, isNull);
    expect(reader.title, 'Treasure Island');
    expect(reader.chapterCount, 12);
    expect(
      reader.startLocator,
      const BookLocator(chapter: 2, block: 5, offset: 3),
    );
  });

  test('a book never opened, or a place it cannot read, starts at the '
      'beginning', () async {
    for (final locator in ['', 'page=4', '{"chapter":99}', '{"chapter":-1}']) {
      state = ReadingState(locator: locator);
      final reader = controller();
      await reader.load();
      expect(reader.startLocator, isNull, reason: locator);
      expect(reader.error, isNull, reason: locator);
      reader.dispose();
    }

    stateError = const ApiException(500);
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();
    expect(reader.error, isNull, reason: 'the book still opens');
    expect(reader.startLocator, isNull);
  });

  test('a failed open holds the error, and load retries', () async {
    manifestError = const ApiException(500);
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();
    expect(reader.error, isA<ApiException>());
    expect(reader.isLoading, isFalse);

    manifestError = null;
    await reader.load();
    expect(reader.error, isNull);
    expect(reader.chapterCount, 12);
  });

  test('a protected book opens with its refusal', () async {
    final reader = controller(
      book: const BookManifest(
        title: '',
        chapterSizes: [1],
        unreadable: BookRefusalCode.protected,
      ),
    );
    addTearDown(reader.dispose);
    await reader.load();
    expect(reader.refusal, BookRefusalCode.protected);
    expect(reader.title, 'treasure-island', reason: 'the file name stands in');
  });

  test('a book the Quark will not open at all is a refusal too', () async {
    manifestError = const BookRefusal(BookRefusalCode.malformed);
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();
    expect(reader.refusal, BookRefusalCode.malformed);
  });

  test('fetches the chapters the view needs once each, and releases the '
      'least recently needed past the cache', () async {
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();

    reader.keepChapters(0, 1);
    reader.keepChapters(0, 1);
    await pumpEventQueue();
    expect(fetched, [0, 1]);
    expect(reader.blocksOf(0), hasLength(10));

    // Walk through the book a chapter at a time.
    for (var first = 1; first < 11; first++) {
      reader.keepChapters(first, first + 1);
      await pumpEventQueue();
    }
    final loaded = [
      for (var i = 0; i < 12; i++)
        if (reader.blocksOf(i) != null) i,
    ];
    expect(loaded, hasLength(2 + BookReaderConfig.keptChapters));
    expect(loaded, containsAll([10, 11]));
    expect(loaded, isNot(contains(0)), reason: 'the first went first');
  });

  test('a chapter that fails holds its error until retried', () async {
    var fail = true;
    final reader = BookReaderController(
      path: 'b.epub',
      loadManifest: (path, {serial}) async => manifest,
      loadChapter: (path, index, {serial}) async {
        if (fail) throw const ApiException(500);
        return _blocks(2);
      },
      loadReadingState: (relPath, {serial}) async => const ReadingState(),
    );
    addTearDown(reader.dispose);
    await reader.load();
    reader.keepChapters(0, 0);
    await pumpEventQueue();
    expect(reader.chapterError(0), isA<ApiException>());

    reader.keepChapters(0, 0);
    await pumpEventQueue();
    expect(reader.chapterError(0), isNotNull, reason: 'no retry by itself');

    fail = false;
    reader.retryChapter(0);
    await pumpEventQueue();
    expect(reader.chapterError(0), isNull);
    expect(reader.blocksOf(0), hasLength(2));
  });

  test('progress is measured in chapter sizes', () async {
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();
    reader.keepChapters(1, 1);
    await pumpEventQueue();

    expect(reader.progressAt(const BookLocator(chapter: 0)), 0);
    // Chapter 0 (100) and half of chapter 1 (150) of 1000.
    expect(reader.progressAt(const BookLocator(chapter: 1, block: 5)), 0.25);
  });

  testWidgets('saves the place once the reader rests, not on every move', (
    tester,
  ) async {
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();

    reader.savePosition(const BookLocator(chapter: 1, block: 1));
    await tester.pump(const Duration(seconds: 1));
    reader.savePosition(const BookLocator(chapter: 1, block: 2));
    await tester.pump(const Duration(seconds: 1));
    expect(saved, isEmpty);

    await tester.pump(BookReaderConfig.saveDelay);
    expect(saved, hasLength(1));
    expect(
      ReadingState(locator: saved.single.locator).bookLocator,
      const BookLocator(chapter: 1, block: 2),
    );
    expect(saved.single.progress, inInclusiveRange(0, 1));
  });

  test('closing the book saves a place still waiting, and the place it '
      'opened on is not saved again', () async {
    const start = BookLocator(chapter: 2, block: 5);
    state = ReadingState(locator: ReadingState.encodeBookLocator(start));
    final reader = controller();
    await reader.load();

    reader.savePosition(start);
    await reader.flush();
    expect(saved, isEmpty);

    reader.savePosition(const BookLocator(chapter: 2, block: 6));
    reader.dispose();
    await pumpEventQueue();
    expect(saved, hasLength(1));
  });

  group('text and page settings (#4853)', () {
    late ReaderSettings? stored;
    late List<ReaderSettings?> kept;

    setUp(() {
      stored = null;
      kept = [];
    });

    BookReaderController open() {
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async => _blocks(10),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (relPath, {serial, required locator, required progress}) async =>
                const ReadingState(),
        loadReaderSettings: () => stored,
        saveReaderSettings: (settings) async => kept.add(settings),
        loadFont: (font, {regularOnly = false}) async =>
            fontLoads.add('${font.name}${regularOnly ? ' regular' : ''}'),
      );
      addTearDown(reader.dispose);
      return reader;
    }

    test('until something is picked, the size follows the device', () {
      final reader = open()..systemTextScale = 1.5;
      expect(reader.readerSettings, ReaderSettings.startingAt(1.5));
      expect(reader.readerStyle.fontSize, 30);
      expect(kept, isEmpty, reason: 'nothing is kept before a pick');
    });

    test('opens with what the person picked before', () {
      stored = const ReaderSettings(textSize: 43, weight: FontWeight.w700);
      final reader = open()..systemTextScale = 1.5;
      expect(reader.readerSettings, stored);
      expect(reader.readerStyle.fontWeight, FontWeight.w700);
    });

    test('each change is kept, and stays inside the tables', () {
      final reader = open();
      var notified = 0;
      reader.addListener(() => notified++);

      reader.setTextSizeStep(5);
      reader.setWeightStep(2);
      reader.setTextSizeStep(99);
      reader.setWeightStep(-1);

      expect(notified, 4);
      expect(kept.last, ReaderSettings(textSize: ReaderConfig.textSizes.last));
      expect(
        kept[1],
        ReaderSettings(
          textSize: ReaderConfig.textSizes[5],
          weight: FontWeight.w600,
        ),
      );
    });

    test('reset forgets the picks and follows the device again', () {
      stored = const ReaderSettings(textSize: 54, weight: FontWeight.w700);
      final reader = open()..systemTextScale = 1.0;

      reader.resetReaderSettings();

      expect(kept, [null]);
      expect(reader.readerSettings, const ReaderSettings());
    });

    test('page color picks are kept, and Dark or Black is the night '
        'color', () {
      final reader = open();
      final palettes = QuarkReaderPalettes.standard;
      expect(reader.readerPalette(palettes), isNull, reason: 'match the app');

      reader.setPageColor('black');
      expect(reader.readerPalette(palettes), palettes.black);
      expect(kept.last?.nightColor, 'black');

      reader.setPageColor('sepia');
      expect(kept.last?.nightColor, 'black', reason: 'sepia is not a night');
      reader.setPageColor(QuarkReaderPalette.customId);
      reader.setCustomText(const Color(0xFFFFFFFF));
      reader.setCustomPage(const Color(0xFF000000));
      expect(reader.readerPalette(palettes)?.page, const Color(0xFF000000));

      reader.setDarkAtNight(true);
      reader.setNightStart(const TimeOfDay(hour: 22, minute: 30));
      reader.setNightEnd(const TimeOfDay(hour: 6, minute: 15));
      reader.setDimPictures(false);
      expect(
        kept.last,
        const ReaderSettings(
          pageColor: QuarkReaderPalette.customId,
          customPage: Color(0xFF000000),
          customText: Color(0xFFFFFFFF),
          darkAtNight: true,
          nightStart: 22 * 60 + 30,
          nightEnd: 6 * 60 + 15,
          nightColor: 'black',
          dimPictures: false,
        ),
      );

      reader.setPageColor(null);
      expect(kept.last?.pageColor, isNull);
    });

    test('a book opens in the default font, loaded first', () async {
      final reader = open();
      expect(reader.readerSettings.font, ReaderConfig.defaultFont);
      expect(reader.readerStyle.fontFamily, BookFont.newsreader.fontFamily);
      await reader.load();
      expect(fontLoads, ['newsreader']);
    });

    test('opens in the font picked before', () async {
      stored = const ReaderSettings(font: BookFont.openDyslexic);
      final reader = open();
      await reader.load();
      expect(reader.readerStyle.fontFamily, BookFont.openDyslexic.fontFamily);
      expect(fontLoads, ['openDyslexic']);
    });

    test('a font that will not load still opens the book', () async {
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async => _blocks(10),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (relPath, {serial, required locator, required progress}) async =>
                const ReadingState(),
        loadReaderSettings: () => stored,
        saveReaderSettings: (settings) async {},
        loadFont: (font, {regularOnly = false}) async =>
            throw Exception('no font'),
      );
      addTearDown(reader.dispose);
      await reader.load();
      expect(reader.isLoading, isFalse);
      expect(reader.manifest, manifest);
    });

    test('picking a font keeps it and loads all its faces', () async {
      final reader = open()..setWeightStep(1);
      reader.setFont(BookFont.literata);
      reader.setFont(BookFont.literata);
      await pumpEventQueue();
      expect(
        kept.last,
        const ReaderSettings(weight: FontWeight.w500, font: BookFont.literata),
      );
      expect(kept, hasLength(2), reason: 'the same font twice is one pick');
      expect(fontLoads, contains('literata'));
      expect(reader.readerStyle.fontFamily, BookFont.literata.fontFamily);
    });

    test('opening the panel loads every font for its name', () async {
      final reader = open()..toggleSettings();
      await pumpEventQueue();
      expect(fontLoads, [
        for (final font in ReaderConfig.fonts) '${font.name} regular',
      ]);
      fontLoads.clear();
      reader.toggleSettings();
      expect(fontLoads, isEmpty, reason: 'closing loads nothing');
    });

    test('reset goes back to the default font', () {
      stored = const ReaderSettings(font: BookFont.geist);
      final reader = open()..resetReaderSettings();
      expect(reader.readerSettings.font, ReaderConfig.defaultFont);
    });

    test('the panel opens and closes', () {
      final reader = open();
      expect(reader.settingsOpen, isFalse);
      reader.toggleSettings();
      expect(reader.settingsOpen, isTrue);
      reader.closeSettings();
      expect(reader.settingsOpen, isFalse);
    });
  });

  // #4893: the end of the book offers the next in its series.
  group('next in the series', () {
    Book entry(String path, double index, {String series = 'Pirates'}) => Book(
      path: path,
      fileName: path,
      title: path,
      series: series,
      seriesIndex: index,
    );

    test('is asked for once the last chapter is needed', () async {
      library = [
        entry('books/treasure-island.epub', 1),
        entry('books/three.epub', 3),
        entry('books/two.epub', 2),
        entry('books/other.epub', 2, series: 'Other'),
      ];
      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();

      reader.keepChapters(0, 1);
      await pumpEventQueue();
      expect(listed, 0);
      expect(reader.next, isNull);

      reader.keepChapters(10, 11);
      await pumpEventQueue();
      reader.keepChapters(10, 11);
      await pumpEventQueue();
      expect(listed, 1);
      expect(reader.book?.path, 'books/treasure-island.epub');
      expect(reader.next?.path, 'books/two.epub');
    });

    test('is none for a book in no series, or one the library lacks', () async {
      library = [
        entry('books/treasure-island.epub', 0, series: ''),
        entry('books/two.epub', 2, series: ''),
      ];
      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();
      reader.keepChapters(10, 11);
      await pumpEventQueue();
      expect(reader.next, isNull);
    });
  });
  group('moving around (#4846)', () {
    // Five chapters of ten blocks, 1000 characters each; block 7 of
    // chapter 3 is where the element `dog` starts.
    List<QuarkDocumentBlock> chapterBlocks(int index) => [
      for (var i = 0; i < 10; i++)
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'Chapter $index, part $i')],
          characters: 1000,
          anchors: index == 3 && i == 7 ? const ['dog'] : const [],
        ),
    ];

    const book = BookManifest(
      title: 'Treasure Island',
      chapterSizes: [100, 100, 100, 100, 100],
      contents: [
        BookContentsEntry(title: 'Cover', chapter: 0),
        BookContentsEntry(
          title: 'Part One',
          chapter: 1,
          children: [
            BookContentsEntry(title: 'The Old Sea-dog', chapter: 1),
            BookContentsEntry(title: 'Black Dog', chapter: 3, anchor: 'dog'),
          ],
        ),
      ],
    );

    late _FakeView view;

    Future<BookReaderController> open({BookManifest manifest = book}) async {
      view = _FakeView();
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async {
          fetched.add(index);
          return chapterBlocks(index);
        },
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (relPath, {serial, required locator, required progress}) async =>
                const ReadingState(),
        loadReaderSettings: () => null,
        saveReaderSettings: (settings) async {},
        listBooks: (sort, filters) async => const [],
        view: view,
      );
      addTearDown(reader.dispose);
      await reader.load();
      return reader;
    }

    test('reads the table of contents from the manifest', () {
      final manifest = BookManifest.fromJson({
        'metadata': {'title': 'Treasure Island'},
        'spine': [
          {'size': 10},
          {'size': 20},
        ],
        'contents': [
          {
            'title': ' Part One ',
            'spine': -1,
            'children': [
              {'title': 'Black Dog', 'spine': 1, 'fragment': 'dog'},
            ],
          },
          'not an entry',
        ],
      });
      expect(manifest.contents, const [
        BookContentsEntry(
          title: 'Part One',
          chapter: -1,
          children: [
            BookContentsEntry(title: 'Black Dog', chapter: 1, anchor: 'dog'),
          ],
        ),
      ]);
      expect(BookManifest.fromJson(const {}).contents, isEmpty);
    });

    test('a contents entry goes to the block its anchor starts at, and '
        'closes the contents', () async {
      final reader = await open();
      reader.toggleContents();
      expect(reader.contentsOpen, isTrue);

      await reader.goToEntry(book.contents[1].children[1]);

      expect(view.jumps, [const BookLocator(chapter: 3, block: 7)]);
      expect(reader.contentsOpen, isFalse);
      expect(reader.currentChapter, 3);
      expect(reader.canGoBack, isTrue);
      expect(reader.backChapterName, 'Cover');
    });

    test('only one panel is open at a time', () async {
      final reader = await open();
      reader.toggleContents();
      reader.toggleSettings();
      expect(reader.settingsOpen, isTrue);
      expect(reader.contentsOpen, isFalse);
      reader.toggleContents();
      expect(reader.contentsOpen, isTrue);
      expect(reader.settingsOpen, isFalse);
    });

    test('back returns to where the reader was, one jump at a time', () async {
      final reader = await open();
      reader.savePosition(const BookLocator(chapter: 1, block: 2));
      await reader.goToChapter(3);
      await reader.followLink(const QuarkDocumentLocator(spine: 4));

      expect(reader.backChapterName, 'Black Dog');
      reader.goBack();
      expect(view.jumps.last, const BookLocator(chapter: 3));
      expect(reader.backChapterName, 'The Old Sea-dog');
      reader.goBack();
      expect(view.jumps.last, const BookLocator(chapter: 1, block: 2));
      expect(reader.canGoBack, isFalse);
      expect(reader.currentChapter, 1);
    });

    test('dismissing forgets the way back', () async {
      final reader = await open();
      await reader.goToChapter(2);
      reader.forgetJumps();
      expect(reader.canGoBack, isFalse);
      expect(reader.backChapterName, isNull);
    });

    test('reading on a few pages from where a jump landed forgets the way '
        'back, a little does not', () async {
      final reader = await open();
      reader.keepChapters(2, 4);
      await pumpEventQueue();
      await reader.goToChapter(3);

      reader.savePosition(const BookLocator(chapter: 3, block: 2));
      expect(reader.canGoBack, isTrue, reason: '2000 characters is not far');

      reader.savePosition(const BookLocator(chapter: 3, block: 6));
      expect(reader.canGoBack, isFalse, reason: '6000 characters is');
    });

    test(
      'the scrubber goes to the chapter and block that far through',
      () async {
        final reader = await open();
        expect(reader.chapterStarts, [0, 0.2, 0.4, 0.6, 0.8]);

        await reader.goToFraction(0.5);
        expect(view.jumps.last, const BookLocator(chapter: 2, block: 5));
        await reader.goToFraction(1);
        expect(view.jumps.last, const BookLocator(chapter: 4, block: 9));
        await reader.goToFraction(0);
        expect(view.jumps.last, const BookLocator(chapter: 0));
        expect(reader.canGoBack, isTrue);
      },
    );

    test('names each chapter by the contents entry it falls under', () async {
      final reader = await open();
      expect(reader.chapterNames, [
        'Cover',
        'The Old Sea-dog',
        'The Old Sea-dog',
        'Black Dog',
        'Black Dog',
      ]);

      final plain = await open(
        manifest: const BookManifest(title: '', chapterSizes: [1, 1]),
      );
      expect(plain.chapterNames, ['Chapter 1', 'Chapter 2']);
    });

    test('a link outside the book\'s chapters goes nowhere', () async {
      final reader = await open();
      await reader.followLink(const QuarkDocumentLocator(spine: 9));
      expect(view.jumps, isEmpty);
      expect(reader.canGoBack, isFalse);
    });
  });
}

/// Records the jumps the controller asks of the view.
class _FakeView implements QuarkBookViewController {
  final jumps = <BookLocator>[];

  @override
  void jumpTo(BookLocator locator) => jumps.add(locator);
}

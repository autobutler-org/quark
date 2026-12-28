import 'dart:convert';

import 'package:flutter/widgets.dart' show Orientation, Rect;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_text_locator.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark/utils/pdf_reader_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pdf_fixtures.dart';

/// The PDF reader's place (#4902): where a PDF opens, the note that it
/// opened where another device left off, and saving the place as the reader
/// reads and when they close it.
void main() {
  late List<({String path, String? serial, String locator, double progress})>
  saved;
  late ReadingState state;
  late Object? loadError;
  late String deviceName;

  setUp(() {
    saved = [];
    state = const ReadingState();
    loadError = null;
    deviceName = 'Kitchen tablet';
  });

  PdfReaderController controller({
    Duration saveDelay = const Duration(milliseconds: 5),
    bool saveFails = false,
  }) => PdfReaderController(
    listAnnotations: (_, {serial}) async => const [],
    path: 'papers/report.pdf',
    serial: 'disk-2',
    saveDelay: saveDelay,
    loadReadingState: (relPath, {serial}) async {
      if (loadError case final error?) throw error;
      return state;
    },
    saveReadingState:
        (
          relPath, {
          serial,
          required locator,
          required progress,
          deviceName,
        }) async {
          if (saveFails) throw ApiException(503, 'save');
          saved.add((
            path: relPath,
            serial: serial,
            locator: locator,
            progress: progress,
          ));
          return ReadingState(locator: locator, progress: progress);
        },
    loadDeviceName: () async => deviceName,
  );

  group('resume', () {
    test('opens at the saved page and place on it', () async {
      state = const ReadingState(
        locator: '{"page":12,"y":0.4}',
        progress: 0.3,
        deviceName: 'Kitchen tablet',
      );
      final reader = controller();
      expect(reader.isLoading, isTrue);
      await reader.load();
      expect(reader.isLoading, isFalse);
      expect(reader.startLocator, const PdfLocator(page: 12, offset: 0.4));
      reader.dispose();
    });

    test(
      'a PDF never opened, or a place it cannot read, opens at the start',
      () async {
        for (final locator in [
          '',
          '{"chapter":3,"block":1,"offset":0}',
          'not json',
          '{"page":0}',
        ]) {
          state = ReadingState(locator: locator);
          final reader = controller();
          await reader.load();
          expect(reader.startLocator, isNull, reason: locator);
          reader.dispose();
        }
      },
    );

    test('a place the Quark cannot give opens at the start', () async {
      loadError = ApiException(500, 'load');
      final reader = controller();
      await reader.load();
      expect(reader.isLoading, isFalse);
      expect(reader.startLocator, isNull);
      reader.dispose();
    });
  });

  group('the other-device notice', () {
    test('says which device the place came from', () async {
      state = const ReadingState(
        locator: '{"page":5,"y":0}',
        deviceName: 'Chrome on macOS',
      );
      final reader = controller();
      await reader.load();
      expect(
        reader.resumeNotice,
        'Picked up where you left off on Chrome on macOS',
      );
      reader.dismissNotice();
      expect(reader.resumeNotice, isNull);
      reader.dispose();
    });

    test('says nothing when this device saved the place', () async {
      state = const ReadingState(
        locator: '{"page":5,"y":0}',
        deviceName: 'Kitchen tablet',
      );
      final reader = controller();
      await reader.load();
      expect(reader.resumeNotice, isNull);
      reader.dispose();
    });

    test('says nothing with no place, or no name on either side', () async {
      for (final (locator, savedOn, here) in [
        ('', 'Chrome on macOS', 'Kitchen tablet'),
        ('{"page":5}', '', 'Kitchen tablet'),
        ('{"page":5}', 'Chrome on macOS', ''),
      ]) {
        state = ReadingState(locator: locator, deviceName: savedOn);
        deviceName = here;
        final reader = controller();
        await reader.load();
        expect(reader.resumeNotice, isNull, reason: '$locator $savedOn $here');
        reader.dispose();
      }
    });

    test('goes once the reader turns the page', () async {
      state = const ReadingState(
        locator: '{"page":5,"y":0}',
        deviceName: 'Chrome on macOS',
      );
      final reader = controller();
      await reader.load();
      reader.showPlace(const PdfLocator(page: 5), 20);
      expect(reader.resumeNotice, isNotNull);
      reader.showPlace(const PdfLocator(page: 5, offset: 0.5), 20);
      expect(reader.resumeNotice, isNotNull);
      reader.showPlace(const PdfLocator(page: 6), 20);
      expect(reader.resumeNotice, isNull);
      reader.dispose();
    });
  });

  group('saving', () {
    test('saves the place once the reader rests on it', () async {
      final reader = controller();
      await reader.load();
      reader.showPlace(const PdfLocator(page: 2), 10);
      reader.showPlace(const PdfLocator(page: 3, offset: 0.25), 10);
      expect(saved, isEmpty);
      // A busy machine fires the save late, so wait for the save itself.
      for (var i = 0; i < 200 && saved.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(saved, [
        (
          path: 'papers/report.pdf',
          serial: 'disk-2',
          locator: '{"page":3,"y":0.25}',
          progress: 0.3,
        ),
      ]);
      reader.dispose();
    });

    test('closing saves a place still waiting', () async {
      final reader = controller(saveDelay: const Duration(hours: 1));
      await reader.load();
      reader.showPlace(const PdfLocator(page: 10, offset: 0.5), 10);
      reader.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(saved.single.locator, '{"page":10,"y":0.5}');
      // The last page is the whole PDF read.
      expect(saved.single.progress, 1.0);
    });

    test('does not save the place it opened at again', () async {
      state = const ReadingState(locator: '{"page":4,"y":0.5}');
      final reader = controller(saveDelay: const Duration(hours: 1));
      await reader.load();
      reader.showPlace(const PdfLocator(page: 4, offset: 0.5), 10);
      reader.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(saved, isEmpty);
    });

    test('a save that fails is dropped without an error', () async {
      final reader = controller(saveFails: true);
      await reader.load();
      reader.showPlace(const PdfLocator(page: 2), 10);
      await expectLater(reader.flush(), completes);
      reader.dispose();
    });
  });

  group('the scrubber', () {
    test('marks each page and finds the page along it', () async {
      final reader = controller();
      await reader.load();
      reader.showPlace(const PdfLocator(page: 3), 4);
      expect(reader.pageStarts, [0, 0.25, 0.5, 0.75]);
      expect(reader.pageNames, ['Page 1', 'Page 2', 'Page 3', 'Page 4']);
      expect(reader.scrubberPosition, 0.5);
      expect(reader.pageAt(0), 1);
      expect(reader.pageAt(0.6), 3);
      expect(reader.pageAt(1), 4);
      reader.dispose();
    });
  });

  test('the locator reads what it writes', () {
    const place = PdfLocator(page: 7, offset: 0.33333);
    expect(place.encode(), '{"page":7,"y":0.333}');
    expect(
      ReadingState(locator: place.encode()).pdfLocator,
      const PdfLocator(page: 7, offset: 0.333),
    );
  });

  // #4903: the view is kept on this device, apart for each orientation.
  group('view', () {
    late Map<Orientation, PdfViewSettings> views;
    late List<(Orientation, PdfViewSettings)> kept;

    setUp(() {
      views = {
        Orientation.landscape: const PdfViewSettings(
          mode: PdfViewMode.twoPages,
        ),
      };
      kept = [];
    });

    PdfReaderController viewed({bool keepFails = false}) => PdfReaderController(
      listAnnotations: (_, {serial}) async => const [],
      path: 'papers/report.pdf',
      loadReadingState: (relPath, {serial}) async => const ReadingState(),
      saveReadingState:
          (
            relPath, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => const ReadingState(),
      loadDeviceName: () async => 'Kitchen tablet',
      loadViewSettings: (orientation) =>
          views[orientation] ?? const PdfViewSettings(),
      saveViewSettings: (orientation, settings) async {
        if (keepFails) throw StateError('full');
        kept.add((orientation, settings));
      },
    );

    test('opens scrolling at page width until something is picked', () {
      final reader = viewed();
      expect(reader.viewSettings, const PdfViewSettings());
      expect(reader.viewSettings.mode, PdfViewMode.scrolling);
      expect(reader.viewSettings.fit, PdfPageFit.pageWidth);
      reader.dispose();
    });

    test('turning the screen picks that orientation\'s view', () {
      final reader = viewed();
      var told = 0;
      reader.addListener(() => told++);

      reader.orientation = Orientation.landscape;
      expect(reader.viewSettings.mode, PdfViewMode.twoPages);
      reader.orientation = Orientation.landscape;
      expect(told, 1);

      reader.orientation = Orientation.portrait;
      expect(reader.viewSettings.mode, PdfViewMode.scrolling);
      reader.dispose();
    });

    test('a change is kept for the orientation it was made in', () {
      final reader = viewed()..orientation = Orientation.landscape;
      reader
        ..setCoverAlone(false)
        ..setPageFit(PdfPageFit.wholePage);
      expect(kept.last, (
        Orientation.landscape,
        const PdfViewSettings(
          mode: PdfViewMode.twoPages,
          fit: PdfPageFit.wholePage,
          coverAlone: false,
        ),
      ));
      // Picking what is already chosen keeps nothing again.
      reader.setPageFit(PdfPageFit.wholePage);
      expect(kept, hasLength(2));
      reader.dispose();
    });

    test('changing the mode keeps the page', () {
      final reader = viewed()
        ..showPlace(const PdfLocator(page: 7, offset: 0.2), 20);
      reader.setViewMode(PdfViewMode.onePage);
      expect(reader.page, 7);
      expect(reader.viewSettings.mode, PdfViewMode.onePage);
      reader.dispose();
    });

    test('reset goes back to the defaults', () {
      final reader = viewed()..orientation = Orientation.landscape;
      reader.resetView();
      expect(reader.viewSettings, const PdfViewSettings());
      expect(kept.single, (Orientation.landscape, const PdfViewSettings()));
      reader.dispose();
    });

    test('a view that cannot be kept still shows', () async {
      final reader = viewed(keepFails: true);
      reader.setViewMode(PdfViewMode.onePage);
      await Future<void>.delayed(Duration.zero);
      expect(reader.viewSettings.mode, PdfViewMode.onePage);
      reader.dispose();
    });

    test('the panel opens and closes', () {
      final reader = viewed();
      expect(reader.settingsOpen, isFalse);
      reader.toggleSettings();
      expect(reader.settingsOpen, isTrue);
      reader.closeSettings();
      expect(reader.settingsOpen, isFalse);
      reader.dispose();
    });
  });

  group('PdfViewSettings', () {
    test('reads back what it wrote', () {
      const view = PdfViewSettings(
        mode: PdfViewMode.twoPages,
        fit: PdfPageFit.wholePage,
        coverAlone: false,
        pageColor: PdfPageColor.dark,
        trimMargins: true,
      );
      expect(PdfViewSettings.fromJson(view.toJson()), view);
    });

    test('anything unreadable takes its default', () {
      expect(
        PdfViewSettings.fromJson({
          'mode': 'sideways',
          'fit': 3,
          'pageColor': 'neon',
          'trimMargins': 'yes',
        }),
        const PdfViewSettings(),
      );
    });
  });

  group('fixture PDFs, outline, search, and jump history (#4905)', () {
    late ParsedFixturePdf outlinedPdf;
    late ParsedFixturePdf scannedPdf;
    late List<PdfLocator> jumpedLocators;
    late List<PdfSearchMatch> jumpedMatches;

    setUp(() {
      outlinedPdf = ParsedFixturePdf.parse(buildOutlinedTextPdfBytes());
      scannedPdf = ParsedFixturePdf.parse(buildScannedImageOnlyPdfBytes());
      jumpedLocators = [];
      jumpedMatches = [];
    });

    PdfReaderController fixtureController(
      ParsedFixturePdf fixture, {
      Duration searchDebounce = const Duration(milliseconds: 5),
    }) => PdfReaderController(
      listAnnotations: (_, {serial}) async => const [],
      path: 'papers/fixture.pdf',
      saveDelay: const Duration(milliseconds: 5),
      searchDebounce: searchDebounce,
      initialPageCount: fixture.pageCount,
      loadReadingState: (_, {serial}) async => state,
      saveReadingState:
          (_, {serial, required locator, required progress, deviceName}) async {
            return ReadingState(locator: locator, progress: progress);
          },
      loadDeviceName: () async => deviceName,
      loadOutline: () async => fixture.contents,
      searchPdf: fixture.search,
      jumpToLocator: (target) async => jumpedLocators.add(target),
      jumpToMatch: (match) async => jumpedMatches.add(match),
    );

    test(
      'fixture PDFs are valid PDF 1.4 documents with expected structure',
      () {
        final outlinedRaw = latin1.decode(outlinedPdf.bytes);
        expect(outlinedRaw, startsWith('%PDF-1.4'));
        expect(outlinedRaw, contains('/Outlines'));
        expect(outlinedRaw, contains('xref'));
        expect(outlinedRaw.trimRight(), endsWith('%%EOF'));
        expect(outlinedPdf.pageCount, 3);
        expect(outlinedPdf.hasSearchableText, isTrue);

        final scannedRaw = latin1.decode(scannedPdf.bytes);
        expect(scannedRaw, startsWith('%PDF-1.4'));
        expect(scannedRaw, isNot(contains('/Outlines')));
        expect(scannedRaw, contains('/Subtype /Image'));
        expect(scannedRaw, isNot(contains('BT ')));
        expect(scannedRaw, contains('xref'));
        expect(scannedRaw.trimRight(), endsWith('%%EOF'));
        expect(scannedPdf.pageCount, 2);
        expect(scannedPdf.hasSearchableText, isFalse);
      },
    );

    test('maps PDF outline preserving nested children and null targets', () {
      expect(outlinedPdf.outlineNodes, hasLength(2));
      expect(pdfOutlinePage(outlinedPdf.outlineNodes.first), isNull);
      expect(pdfOutlinePage(outlinedPdf.outlineNodes.first.children[0]), 1);
      expect(pdfOutlinePage(outlinedPdf.outlineNodes.first.children[1]), 2);
      expect(pdfOutlinePage(outlinedPdf.outlineNodes[1]), 3);

      final mapped = outlinedPdf.contents;
      expect(mapped, [
        const BookContentsEntry(
          title: 'Part One',
          chapter: -1,
          children: [
            BookContentsEntry(title: 'Chapter One', chapter: 0),
            BookContentsEntry(title: 'Chapter Two', chapter: 1),
          ],
        ),
        const BookContentsEntry(title: 'Appendix', chapter: 2),
      ]);
      expect(scannedPdf.contents, isEmpty);
    });

    test(
      'buildPdfSearchHit produces single-line snippets and rune offsets',
      () {
        // 😀 is 1 Unicode code point (rune) but 2 UTF-16 code units.
        const text = 'Intro 😀\nline two has Treasure\tinside\nmore words';
        final start = text.indexOf('Treasure');
        final hit = buildPdfSearchHit(
          pageNumber: 4,
          fullText: text,
          start: start,
          end: start + 'Treasure'.length,
        );
        expect(hit.chapter, 'Page 4');
        expect(hit.locator.chapter, 3);
        expect(hit.snippet.contains('\n'), isFalse);
        expect(hit.snippet.contains('\t'), isFalse);
        final matchStartUtf16 = BookSearchHit.utf16OffsetForRune(
          hit.snippet,
          hit.matchStart,
        );
        final matchEndUtf16 = BookSearchHit.utf16OffsetForRune(
          hit.snippet,
          hit.matchEnd,
        );
        expect(
          hit.snippet.substring(matchStartUtf16, matchEndUtf16),
          'Treasure',
        );
        expect(hit.length, 'Treasure'.runes.length);
      },
    );

    test(
      'outlined PDF loads contents, jumps from outline/pages/scrubber, and restores exact Back locator',
      () async {
        final reader = fixtureController(outlinedPdf);
        await reader.load();
        reader.showPlace(const PdfLocator(page: 1, offset: 0.42), 3);

        expect(reader.hasOutline, isTrue);
        expect(reader.contents, hasLength(2));
        expect(reader.canGoBack, isFalse);

        // Open Contents and jump to Appendix (page 3).
        reader.toggleContents();
        expect(reader.contentsOpen, isTrue);
        await reader.goToEntry(reader.contents[1]);
        expect(reader.contentsOpen, isFalse);
        expect(reader.page, 3);
        expect(reader.backPage, 1);
        expect(jumpedLocators.last, const PdfLocator(page: 3));

        // Scrubber jump to page 2 stacks another history entry.
        await reader.goToPageIndex(1);
        expect(reader.page, 2);
        expect(reader.backPage, 3);

        // Back returns to page 3, then to exact origin locator (page 1, y 0.42).
        await reader.goBack();
        expect(reader.page, 3);
        expect(jumpedLocators.last, const PdfLocator(page: 3));

        await reader.goBack();
        expect(reader.currentLocator, const PdfLocator(page: 1, offset: 0.42));
        expect(jumpedLocators.last, const PdfLocator(page: 1, offset: 0.42));
        expect(reader.canGoBack, isFalse);

        // Dismissing clears history without jumping.
        await reader.goToPage(2);
        expect(reader.canGoBack, isTrue);
        reader.forgetJumps();
        expect(reader.canGoBack, isFalse);
        expect(reader.page, 2);

        reader.dispose();
      },
    );

    test(
      'outlined PDF search finds matches across pages, steps with wrap-around, and keeps Back chip',
      () async {
        final reader = fixtureController(outlinedPdf);
        await reader.load();
        reader.showPlace(const PdfLocator(page: 1, offset: 0.25), 3);

        await reader.submitSearch('treasure');
        expect(reader.hasSearched, isTrue);
        expect(reader.hasSearchableText, isTrue);
        expect(reader.searchHits, hasLength(3));
        expect(
          [for (final hit in reader.searchHits) hit.chapter],
          ['Page 1', 'Page 2', 'Page 3'],
        );

        await reader.selectSearchHit(1);
        expect(reader.searchOpen, isFalse);
        expect(reader.activeSearchIndex, 1);
        expect(reader.page, 2);
        expect(reader.backPage, 1);
        expect(jumpedMatches.last.pageNumber, 2);

        // Step next to 2, then wrap to 0.
        await reader.nextSearchMatch();
        expect(reader.activeSearchIndex, 2);
        expect(reader.page, 3);
        await reader.nextSearchMatch();
        expect(reader.activeSearchIndex, 0);
        expect(reader.page, 1);

        // Step previous wraps to 2; Back chip still remembers origin page 1.
        await reader.previousSearchMatch();
        expect(reader.activeSearchIndex, 2);
        expect(reader.backLocator, const PdfLocator(page: 1, offset: 0.25));

        reader.clearSearch();
        expect(reader.searchQuery, isEmpty);
        expect(reader.searchHits, isEmpty);
        expect(reader.activeSearchIndex, isNull);

        reader.dispose();
      },
    );

    test(
      'scanned PDF has no outline and search reports no searchable text',
      () async {
        final reader = fixtureController(scannedPdf);
        await reader.load();
        reader.showPlace(const PdfLocator(page: 1), 2);

        expect(reader.hasOutline, isFalse);
        expect(reader.contents, isEmpty);

        await reader.submitSearch('treasure');
        expect(reader.hasSearched, isTrue);
        expect(reader.searchHits, isEmpty);
        expect(reader.hasSearchableText, isFalse);
        expect(reader.searchEmptyMessage, 'This PDF has no searchable text');

        reader.dispose();
      },
    );

    test(
      'panels are mutually exclusive and searchForSelection runs immediately',
      () async {
        final reader = fixtureController(outlinedPdf);
        await reader.load();
        reader.showPlace(const PdfLocator(page: 1), 3);

        reader.toggleSettings();
        expect(reader.settingsOpen, isTrue);
        expect(reader.contentsOpen, isFalse);
        expect(reader.searchOpen, isFalse);

        reader.toggleContents();
        expect(reader.settingsOpen, isFalse);
        expect(reader.contentsOpen, isTrue);
        expect(reader.searchOpen, isFalse);

        reader.toggleSearch();
        expect(reader.settingsOpen, isFalse);
        expect(reader.contentsOpen, isFalse);
        expect(reader.searchOpen, isTrue);

        await reader.searchForSelection('  Hidden\ntreasure  ');
        expect(reader.searchOpen, isTrue);
        expect(reader.searchQuery, 'Hidden treasure');
        expect(reader.searchHits, hasLength(1));
        expect(reader.searchHits.single.chapter, 'Page 2');

        reader.dispose();
      },
    );
  });

  group('page color and margin trim (#4904)', () {
    test('setPageColor and setTrimMargins update, keep, and reset', () {
      final kept = <PdfViewSettings>[];
      final reader = PdfReaderController(
        listAnnotations: (_, {serial}) async => const [],
        path: 'papers/report.pdf',
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadDeviceName: () async => 'Kitchen tablet',
        loadViewSettings: (_) => const PdfViewSettings(),
        saveViewSettings: (_, settings) async => kept.add(settings),
        loadMarginTrim: (_) => null,
        saveMarginTrim: (_, _) async {},
      );

      reader.setPageColor(PdfPageColor.sepia);
      expect(reader.viewSettings.pageColor, PdfPageColor.sepia);
      reader.setPageColor(PdfPageColor.dark);
      expect(reader.viewSettings.pageColor, PdfPageColor.dark);
      reader.setTrimMargins(true);
      expect(reader.viewSettings.trimMargins, isTrue);
      expect(kept.last.pageColor, PdfPageColor.dark);
      expect(kept.last.trimMargins, isTrue);

      reader.resetView();
      expect(reader.viewSettings.pageColor, PdfPageColor.original);
      expect(reader.viewSettings.trimMargins, isFalse);
      reader.dispose();
    });

    test(
      'loads cached margin trim, saves updates, and marks outlier pages',
      () {
        final initial = PdfMarginTrim(
          odd: const PdfPageBounds(
            left: 0.18,
            top: 0.12,
            right: 0.85,
            bottom: 0.88,
          ),
        );
        final cached = <String, PdfMarginTrim>{};
        final reader = PdfReaderController(
          listAnnotations: (_, {serial}) async => const [],
          path: 'papers/report.pdf',
          loadReadingState: (relPath, {serial}) async => const ReadingState(),
          saveReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
              }) async => const ReadingState(),
          loadDeviceName: () async => 'Kitchen tablet',
          loadViewSettings: (_) => const PdfViewSettings(),
          saveViewSettings: (_, _) async {},
          loadMarginTrim: (_) => initial,
          saveMarginTrim: (key, trim) async => cached[key] = trim,
        );

        expect(reader.marginTrim, initial);
        reader.markOutlierPage(4);
        expect(reader.marginTrim!.outlierPages, contains(4));
        expect(cached[reader.marginTrimKey]!.outlierPages, contains(4));
        reader.dispose();
      },
    );
  });

  group('bookmarks, highlights, and notebook (#4906)', () {
    late List<ReadingAnnotation> remote;
    late List<ReadingAnnotation> savedMarks;
    late List<String> deleted;
    late int saveFailures;
    late int idCounter;
    late List<PdfLocator> jumped;
    late List<({String folder, String name, String body})> uploads;

    setUp(() {
      remote = [];
      savedMarks = [];
      deleted = [];
      saveFailures = 0;
      idCounter = 0;
      jumped = [];
      uploads = [];
    });

    PdfReaderController marksController({
      BookHighlightColor storedColor = BookHighlightColor.yellow,
    }) {
      final reader = PdfReaderController(
        path: 'papers/report.pdf',
        serial: 'disk-2',
        saveDelay: const Duration(hours: 1),
        initialPageCount: 20,
        loadReadingState: (_, {serial}) async =>
            const ReadingState(locator: '{"page":4,"y":0}'),
        saveReadingState:
            (
              _, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => ReadingState(locator: locator, progress: progress),
        loadDeviceName: () async => deviceName,
        listAnnotations: (relPath, {serial}) async => remote,
        saveAnnotation: (annotation) async {
          if (saveFailures > 0) {
            saveFailures--;
            throw const ApiException(500);
          }
          savedMarks.add(annotation);
          return annotation;
        },
        deleteAnnotation: (id) async => deleted.add(id),
        generateId: () => 'id-${++idCounter}',
        annotationRetryDelay: Duration.zero,
        annotationRetryAttempts: 1,
        loadHighlightColor: () => storedColor,
        uploadBytes:
            (
              folder,
              name,
              bytes, {
              serial,
              overwrite = false,
              keepBoth = false,
            }) async {
              uploads.add((
                folder: folder,
                name: name,
                body: utf8.decode(bytes),
              ));
              return ['$folder/$name'];
            },
        jumpToLocator: (target) async => jumped.add(target),
      );
      addTearDown(reader.dispose);
      return reader;
    }

    test('bookmarks the page showing, and again removes it', () async {
      final reader = marksController();
      await reader.load();
      reader.showPlace(const PdfLocator(page: 7, offset: 0.3), 20);
      expect(reader.isCurrentPageBookmarked, isFalse);

      await reader.toggleBookmark();
      expect(reader.isCurrentPageBookmarked, isTrue);
      final mark = savedMarks.single;
      expect(mark.kind, ReadingAnnotationKind.bookmark);
      expect(mark.relPath, 'papers/report.pdf');
      expect(mark.deviceSerial, 'disk-2');
      expect(PdfLocator.parse(mark.startLocator)?.page, 7);
      expect(mark.progress, closeTo(7 / 20, 1e-9));

      reader.showPlace(const PdfLocator(page: 8), 20);
      expect(reader.isCurrentPageBookmarked, isFalse);
      reader.showPlace(const PdfLocator(page: 7, offset: 0.9), 20);
      await reader.toggleBookmark();
      expect(deleted, ['id-1']);
      expect(reader.isCurrentPageBookmarked, isFalse);
    });

    test(
      'highlights a selection with its page, characters and lines',
      () async {
        final reader = marksController();
        await reader.load();
        const lines = [Rect.fromLTRB(0.1, 0.2, 0.9, 0.22)];
        final created = await reader.addHighlight(
          page: 3,
          start: 40,
          end: 75,
          rects: lines,
          text: 'a passage worth keeping',
          color: BookHighlightColor.blue,
          note: '  remember this  ',
        );
        expect(created, isNotNull);
        final mark = savedMarks.single;
        expect(mark.kind, ReadingAnnotationKind.highlight);
        expect(
          PdfTextLocator.parse(mark.startLocator),
          const PdfTextLocator(page: 3, offset: 40, rects: lines),
        );
        expect(
          PdfTextLocator.parse(mark.endLocator),
          const PdfTextLocator(page: 3, offset: 75),
        );
        expect(mark.excerpt, 'a passage worth keeping');
        expect(mark.note, 'remember this');
        expect(mark.color, BookHighlightColor.blue);
        expect(reader.lastHighlightColor, BookHighlightColor.blue);

        final drawn = reader.pdfHighlights.single;
        expect(drawn.page, 3);
        expect(drawn.rects, lines);
        expect(drawn.color, BookHighlightColor.blue);
        expect(drawn.note, 'remember this');
      },
    );

    test('a new highlight takes the color last chosen', () async {
      final reader = marksController(storedColor: BookHighlightColor.pink);
      await reader.load();
      await reader.addHighlight(
        page: 1,
        start: 0,
        end: 4,
        rects: const [Rect.fromLTRB(0, 0, 0.1, 0.02)],
        text: 'word',
      );
      expect(savedMarks.single.color, BookHighlightColor.pink);
    });

    test('recolors, notes and removes a highlight', () async {
      final reader = marksController();
      await reader.load();
      final created = await reader.addHighlight(
        page: 2,
        start: 0,
        end: 4,
        rects: const [Rect.fromLTRB(0, 0, 0.1, 0.02)],
        text: 'word',
      );
      await reader.recolorHighlight(created!.id, BookHighlightColor.green);
      expect(reader.pdfHighlights.single.color, BookHighlightColor.green);
      expect(reader.lastHighlightColor, BookHighlightColor.green);
      await reader.updateAnnotationNote(created.id, 'why');
      expect(reader.pdfHighlights.single.note, 'why');
      expect(savedMarks.last.note, 'why');
      await reader.removeAnnotation(created.id);
      expect(reader.pdfHighlights, isEmpty);
      expect(deleted, [created.id]);
    });

    test('a highlight the Quark refuses goes away with a message', () async {
      final reader = marksController();
      await reader.load();
      saveFailures = 5;
      final created = await reader.addHighlight(
        page: 2,
        start: 0,
        end: 4,
        rects: const [Rect.fromLTRB(0, 0, 0.1, 0.02)],
        text: 'word',
      );
      expect(created, isNull);
      expect(reader.pdfHighlights, isEmpty);
      expect(reader.annotationError, isNotNull);
    });

    test('opens with stored marks in the notebook, in page order', () async {
      remote = [
        ReadingAnnotation(
          id: 'b',
          relPath: 'papers/report.pdf',
          kind: ReadingAnnotationKind.highlight,
          startLocator: const PdfTextLocator(
            page: 9,
            offset: 3,
            rects: [Rect.fromLTRB(0.1, 0.6, 0.5, 0.62)],
          ).encode(),
          endLocator: const PdfTextLocator(page: 9, offset: 9).encode(),
          progress: 0.45,
          excerpt: 'later words',
          color: BookHighlightColor.pink,
        ),
        ReadingAnnotation(
          id: 'a',
          relPath: 'papers/report.pdf',
          kind: ReadingAnnotationKind.bookmark,
          startLocator: const PdfLocator(page: 2).encode(),
          progress: 0.1,
        ),
      ];
      final reader = marksController();
      await reader.load();
      expect(reader.annotationsLoading, isFalse);
      expect([for (final a in reader.annotations) a.id], ['a', 'b']);
      final entries = reader.notebookEntries;
      expect(entries.first.kind, BookNotebookEntryKind.bookmark);
      expect(entries.first.chapterTitle, 'Page 2');
      expect(entries.last.kind, BookNotebookEntryKind.highlight);
      expect(entries.last.chapterTitle, 'Page 9');
      expect(entries.last.color, BookHighlightColor.pink);
      expect(entries.last.excerpt, 'later words');
      expect(reader.notebookMarkdown, contains('later words'));
      expect(reader.notebookFileName, 'report - notes.md');

      reader.toggleNotebook();
      expect(reader.notebookOpen, isTrue);
      await reader.goToAnnotation('b');
      expect(reader.notebookOpen, isFalse);
      expect(jumped.last, const PdfLocator(page: 9, offset: 0.6));
      expect(reader.backPage, 4);

      final saved = await reader.exportNotesToFolder('/Notes');
      expect(saved, 'report - notes.md');
      expect(uploads.single.body, contains('later words'));
    });

    test('a mark list that cannot be read says so in the notebook', () async {
      final reader = PdfReaderController(
        path: 'papers/report.pdf',
        loadReadingState: (_, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              _, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadDeviceName: () async => '',
        listAnnotations: (_, {serial}) async => throw const ApiException(503),
      );
      addTearDown(reader.dispose);
      await reader.load();
      expect(reader.isLoading, isFalse);
      expect(reader.annotationsLoadError, isA<ApiException>());
      expect(reader.annotationsLoading, isFalse);
    });
  });

  group('shared reader warmth (#5482)', () {
    test('reads and persists warmth in ReaderSettings while preserving EPUB '
        'typography choices on update and reset', () {
      ReaderSettings? stored = const ReaderSettings(
        font: BookFont.literata,
        textSize: 27,
        pageColor: 'sepia',
        warmth: 0.3,
      );
      final saved = <ReaderSettings?>[];
      final reader = PdfReaderController(
        path: 'papers/report.pdf',
        loadReadingState: (_, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              _, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadDeviceName: () async => 'This phone',
        listAnnotations: (_, {serial}) async => const [],
        loadReaderSettings: () => stored,
        saveReaderSettings: (next) async {
          stored = next;
          saved.add(next);
        },
      );
      addTearDown(reader.dispose);

      expect(reader.warmth, 0.3);
      expect(reader.warmthStep, 3);

      reader.setWarmthStep(7);
      expect(reader.warmth, 0.7);
      expect(reader.warmthStep, 7);
      expect(saved.last?.warmth, 0.7);
      expect(saved.last?.font, BookFont.literata);
      expect(saved.last?.textSize, 27);
      expect(saved.last?.pageColor, 'sepia');

      // Clamps out-of-range steps cleanly.
      reader.setWarmthStep(99);
      expect(reader.warmth, 1.0);
      reader.setWarmthStep(-4);
      expect(reader.warmth, 0.0);

      // Resetting PDF view resets warmth to 0.0 without erasing EPUB font or
      // text size.
      reader.setWarmthStep(5);
      reader.setViewMode(PdfViewMode.onePage);
      reader.resetView();
      expect(reader.viewSettings, const PdfViewSettings());
      expect(reader.warmth, 0.0);
      expect(reader.warmthStep, 0);
      expect(stored?.warmth, 0.0);
      expect(stored?.font, BookFont.literata);
      expect(stored?.textSize, 27);
    });
  });
}

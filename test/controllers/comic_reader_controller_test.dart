import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/comic_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/comic_manifest.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

final _samplePng = Uint8List.fromList(const [0x89, 0x50, 0x4e, 0x47]);

ComicManifest _sampleManifest({bool rtl = false, int pages = 5}) =>
    ComicManifest(
      title: 'Space Quest',
      rightToLeft: rtl,
      maxPageBytes: 4096,
      pages: [
        for (var i = 0; i < pages; i++)
          ComicPageInfo(
            index: i,
            name: 'page${i + 1}.png',
            mediaType: 'image/png',
            size: 128,
          ),
      ],
    );

void main() {
  group('ComicReaderController', () {
    test(
      'loads manifest, sets RTL default from ComicInfo, restores saved page, and preloads ahead',
      () async {
        final fetched = <int>[];
        final controller = ComicReaderController(
          path: 'comics/manga.cbz',
          loadManifest: (_, {serial}) async => _sampleManifest(rtl: true),
          loadPageBytes: (_, index, {serial, maxBytes = 0}) async {
            fetched.add(index);
            return _samplePng;
          },
          loadReadingState: (_, {serial}) async => ReadingState(
            locator: ReadingState.encodeComicPage(2),
            progress: 0.5,
          ),
          saveReadingState:
              (_, {serial, required locator, required progress}) async =>
                  ReadingState(locator: locator, progress: progress),
          saveDelay: const Duration(milliseconds: 20),
        );
        addTearDown(controller.dispose);

        await controller.load();
        await Future<void>.delayed(Duration.zero);

        expect(controller.isLoading, isFalse);
        expect(controller.title, 'Space Quest');
        expect(controller.rightToLeft, isTrue);
        expect(controller.startPage, 2);
        expect(controller.currentPage, 2);
        expect(fetched, containsAll([2, 3]));
        expect(controller.bytesOf(2), _samplePng);
        expect(controller.bytesOf(3), _samplePng);
      },
    );

    test('saves page locator on turn and flushes on dispose', () async {
      final saved = <(String, double)>[];
      final controller = ComicReaderController(
        path: 'comics/issue1.cbz',
        loadManifest: (_, {serial}) async => _sampleManifest(pages: 5),
        loadPageBytes: (_, index, {serial, maxBytes = 0}) async => _samplePng,
        loadReadingState: (_, {serial}) async => const ReadingState(),
        saveReadingState:
            (_, {serial, required locator, required progress}) async {
              saved.add((locator, progress));
              return ReadingState(locator: locator, progress: progress);
            },
        saveDelay: const Duration(hours: 1),
      );

      await controller.load();
      controller.onPageChanged(3);
      expect(saved, isEmpty);

      await controller.flush();
      expect(saved, [(ReadingState.encodeComicPage(3), 0.75)]);

      controller.onPageChanged(4);
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(saved.last, (ReadingState.encodeComicPage(4), 1.0));
    });

    test('switches layout mode and toggles right-to-left', () async {
      final controller = ComicReaderController(
        path: 'comics/issue1.cbz',
        loadManifest: (_, {serial}) async => _sampleManifest(rtl: false),
        loadPageBytes: (_, index, {serial, maxBytes = 0}) async => _samplePng,
        loadReadingState: (_, {serial}) async => const ReadingState(),
        saveReadingState:
            (_, {serial, required locator, required progress}) async =>
                ReadingState(locator: locator, progress: progress),
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.layoutMode, ComicLayoutMode.singlePage);
      expect(controller.rightToLeft, isFalse);

      controller.setLayoutMode(ComicLayoutMode.twoPage);
      controller.toggleRightToLeft();
      expect(controller.layoutMode, ComicLayoutMode.twoPage);
      expect(controller.rightToLeft, isTrue);
    });

    test(
      'refuses declared-oversize page before calling loadPageBytes',
      () async {
        final fetched = <int>[];
        final controller = ComicReaderController(
          path: 'comics/huge.cbz',
          loadManifest: (_, {serial}) async => const ComicManifest(
            title: 'Huge',
            maxPageBytes: 1024,
            pages: [
              ComicPageInfo(
                index: 0,
                name: 'huge.png',
                mediaType: 'image/png',
                size: 8192,
              ),
            ],
          ),
          loadPageBytes: (_, index, {serial, maxBytes = 0}) async {
            fetched.add(index);
            return _samplePng;
          },
          loadReadingState: (_, {serial}) async => const ReadingState(),
          saveReadingState:
              (_, {serial, required locator, required progress}) async =>
                  ReadingState(locator: locator, progress: progress),
        );
        addTearDown(controller.dispose);

        await controller.load();
        await Future<void>.delayed(Duration.zero);
        expect(fetched, isEmpty);
      },
    );

    test('exposes BookRefusal when manifest is rejected with 422', () async {
      final controller = ComicReaderController(
        path: 'comics/broken.cbz',
        loadManifest: (_, {serial}) async =>
            throw const BookRefusal(BookRefusalCode.malformed),
        loadPageBytes: (_, index, {serial, maxBytes = 0}) async => _samplePng,
        loadReadingState: (_, {serial}) async => const ReadingState(),
        saveReadingState:
            (_, {serial, required locator, required progress}) async =>
                ReadingState(locator: locator, progress: progress),
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.refusal, BookRefusalCode.malformed);
    });
  });

  group('ReadingState comic locator', () {
    test('round-trips comic page locator and ignores EPUB locators', () {
      final encoded = ReadingState.encodeComicPage(7);
      expect(ReadingState(locator: encoded).comicPage, 7);
      expect(
        ReadingState(
          locator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 1, block: 2),
          ),
        ).comicPage,
        isNull,
      );
      expect(const ReadingState(locator: '{"page":-1}').comicPage, isNull);
    });
  });
}

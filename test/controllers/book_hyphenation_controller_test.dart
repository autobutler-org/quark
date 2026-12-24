// cspell:ignore Dclo
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/book_annotation_anchoring.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Tests manifest language parsing, `ReaderSettings.hyphenate` persistence,
/// publisher soft-hyphen anchor normalization, and lazy hyphenator loading in
/// `BookReaderController` with injectable functions (#4858).
void main() {
  final fakeEnHyphenator = BookHyphenator(
    languageId: 'en-us',
    breakOffsets: (_) => const [],
  );

  BookReaderController makeController({
    required BookManifest manifest,
    ReaderSettings? initial,
    List<ReaderSettings?>? saved,
    List<String>? loadedTags,
    bool supportsSoftHyphenRendering = true,
    String deviceCountryCode = 'US',
    BookHyphenator? Function(String tag)? onLoadHyphenator,
  }) => BookReaderController(
    path: 'books/test.epub',
    onReachable: const Stream<void>.empty(),
    loadDeviceName: () async => 'Pixel 8',
    loadDeviceId: () async => 'dev-1',
    loadLocalPlace: (_, {serial}) async => null,
    saveLocalPlace: (_, _, {serial}) async {},
    deleteLocalPlace: (_, {serial}) async {},
    loadManifest: (_, {serial}) async => manifest,
    loadChapter: (_, _, {serial}) async => const [],
    loadReadingState: (_, {serial}) async => const ReadingState(),
    saveReadingState:
        (_, {serial, required locator, required progress, deviceName}) async =>
            const ReadingState(),
    loadReaderSettings: () => initial,
    saveReaderSettings: (settings) async => saved?.add(settings),
    loadReaderStyles: () async => const [],
    saveReaderStyles: (styles) async => styles,
    listBooks: (_, _) async => const [],
    loadFont: (_, {regularOnly = false}) async {},
    supportsSoftHyphenRendering: supportsSoftHyphenRendering,
    deviceCountryCode: deviceCountryCode,
    loadHyphenator: (tag, {deviceCountryCode}) async {
      loadedTags?.add(tag);
      return onLoadHyphenator != null
          ? onLoadHyphenator(tag)
          : fakeEnHyphenator;
    },
  );

  group('BookManifest.language & ReaderSettings.hyphenate', () {
    test('BookManifest.fromJson reads trimmed metadata.language', () {
      final parsed = BookManifest.fromJson({
        'metadata': {'title': 'Moby-Dick', 'language': '  en-US  '},
        'spine': [
          {'size': 1200},
        ],
      });
      expect(parsed.language, 'en-US');

      final missing = BookManifest.fromJson({
        'metadata': {'title': 'Notes'},
        'spine': [
          {'size': 500},
        ],
      });
      expect(missing.language, '');
    });

    test('ReaderSettings.hyphenate defaults to true and round-trips JSON', () {
      const defaults = ReaderSettings();
      expect(defaults.hyphenate, ReaderConfig.defaultHyphenate);
      expect(defaults.hyphenate, isTrue);

      final off = defaults.copyWith(hyphenate: false);
      expect(ReaderSettings.fromJson(off.toJson()), off);

      // Older saved JSON without a hyphenate key reads as true.
      final legacy = ReaderSettings.fromJson(const {'textAlign': 'justify'});
      expect(legacy.hyphenate, isTrue);
      expect(legacy.textAlign, BookTextAlign.justify);

      // bookReaderStyleFor attaches hyphenator only when justified & enabled.
      expect(
        bookReaderStyleFor(
          const ReaderSettings(textAlign: BookTextAlign.left, hyphenate: true),
          hyphenator: fakeEnHyphenator,
        ).hyphenator,
        isNull,
      );
      expect(
        bookReaderStyleFor(
          const ReaderSettings(
            textAlign: BookTextAlign.justify,
            hyphenate: false,
          ),
          hyphenator: fakeEnHyphenator,
        ).hyphenator,
        isNull,
      );
      expect(
        bookReaderStyleFor(
          const ReaderSettings(
            textAlign: BookTextAlign.justify,
            hyphenate: true,
          ),
          hyphenator: fakeEnHyphenator,
        ).hyphenator,
        fakeEnHyphenator,
      );
    });

    test('resolveHighlightAnchor matches excerpts across publisher U+00AD', () {
      final annotation = ReadingAnnotation(
        id: 'h1',
        relPath: 'books/test.epub',
        kind: ReadingAnnotationKind.highlight,
        startLocator: ReadingState.encodeBookLocator(
          const BookLocator(chapter: 0, block: 0, offset: 3),
        ),
        endLocator: ReadingState.encodeBookLocator(
          const BookLocator(chapter: 0, block: 0, offset: 19),
        ),
        excerpt: 'encyclopedia',
        color: BookHighlightColor.yellow,
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
      );
      const chapters = <int, List<QuarkDocumentBlock>>{
        0: [
          QuarkDocumentParagraph(
            runs: [
              QuarkDocumentRun(
                text: 'An en\u00ADcy\u00ADclo\u00ADpe\u00ADdia entry.',
              ),
            ],
            characters: 25,
          ),
        ],
      };

      final resolved = resolveHighlightAnchor(
        annotation,
        chapters,
        chapterCount: 1,
      );
      expect(resolved.status, AnnotationAnchorStatus.anchored);
    });
  });

  group('BookReaderController lazy hyphenation loading', () {
    test(
      'does not load patterns for Left-aligned books and loads lazily on Justified',
      () async {
        final loaded = <String>[];
        final saved = <ReaderSettings?>[];
        final controller = makeController(
          manifest: const BookManifest(
            title: 'Moby-Dick',
            language: 'en-US',
            chapterSizes: [100],
          ),
          loadedTags: loaded,
          saved: saved,
        );
        addTearDown(controller.dispose);
        await controller.load();

        // Default alignment is Left -> zero pattern assets loaded at startup.
        expect(loaded, isEmpty);
        expect(controller.activeHyphenator, isNull);
        expect(controller.readerStyle.hyphenator, isNull);
        expect(
          controller.hyphenationAvailability,
          BookHyphenationAvailability.available,
        );

        // Switching to Justified lazily loads en-US once.
        controller.setTextAlign(BookTextAlign.justify);
        await Future<void>.delayed(Duration.zero);
        expect(loaded, ['en-US']);
        expect(controller.activeHyphenator, fakeEnHyphenator);
        expect(controller.readerStyle.hyphenator, fakeEnHyphenator);

        // Turning Hyphenate words off disables it immediately and persists.
        controller.setHyphenate(false);
        expect(controller.readerSettings.hyphenate, isFalse);
        expect(saved.last?.hyphenate, isFalse);
        expect(controller.activeHyphenator, isNull);
        expect(controller.readerStyle.hyphenator, isNull);

        // Turning it back on reuses the cached hyphenator without reloading.
        controller.setHyphenate(true);
        await Future<void>.delayed(Duration.zero);
        expect(loaded, ['en-US']);
        expect(controller.activeHyphenator, fakeEnHyphenator);

        // Reset restores defaults (Left alignment, hyphenate = true).
        controller.resetReaderSettings();
        expect(controller.readerSettings.textAlign, BookTextAlign.left);
        expect(controller.readerSettings.hyphenate, isTrue);
        expect(controller.activeHyphenator, isNull);
      },
    );

    test(
      'skips loading and reports unsupportedLanguage for unknown or blank language',
      () async {
        final loaded = <String>[];
        final controller = makeController(
          manifest: const BookManifest(
            title: 'Haiku',
            language: 'ja',
            chapterSizes: [100],
          ),
          initial: const ReaderSettings(textAlign: BookTextAlign.justify),
          loadedTags: loaded,
        );
        addTearDown(controller.dispose);
        await controller.load();
        await Future<void>.delayed(Duration.zero);

        expect(loaded, isEmpty);
        expect(controller.activeHyphenator, isNull);
        expect(
          controller.hyphenationAvailability,
          BookHyphenationAvailability.unsupportedLanguage,
        );
      },
    );

    test(
      'gates hyphenation off when platform lacks soft-hyphen rendering (web)',
      () async {
        final loaded = <String>[];
        final controller = makeController(
          manifest: const BookManifest(
            title: 'Moby-Dick',
            language: 'en-US',
            chapterSizes: [100],
          ),
          initial: const ReaderSettings(textAlign: BookTextAlign.justify),
          loadedTags: loaded,
          supportsSoftHyphenRendering: false,
        );
        addTearDown(controller.dispose);
        await controller.load();
        await Future<void>.delayed(Duration.zero);

        expect(loaded, isEmpty);
        expect(controller.activeHyphenator, isNull);
        expect(
          controller.hyphenationAvailability,
          BookHyphenationAvailability.unsupportedPlatform,
        );
      },
    );
  });
}

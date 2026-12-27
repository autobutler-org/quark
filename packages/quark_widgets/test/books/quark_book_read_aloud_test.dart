import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// Compact on-screen controls for Read Aloud (#4912): renders previous/next
  /// sentence, play/pause, speed picker, sleep timer, voice picker, stop, and
  /// error/retry at narrow and wide viewports, honors tokens, and clears tap-
  /// target and text-scale checks.
  group('QuarkBookReadAloudBar', () {
    Widget bar({
      bool isPlaying = true,
      double speed = 1.0,
      Duration? sleepRemaining,
      bool sleepAtChapterEnd = false,
      VoidCallback? onPreviousSentence,
      VoidCallback? onTogglePlayPause,
      VoidCallback? onNextSentence,
      ValueChanged<double>? onSpeedSelected,
      ValueChanged<Duration>? onSleepAfter,
      VoidCallback? onSleepAtChapterEnd,
      VoidCallback? onSleepOff,
      VoidCallback? onOpenVoices,
      VoidCallback? onStop,
      String? error,
      VoidCallback? onRetry,
    }) => Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: QuarkBookReadAloudBar(
          isPlaying: isPlaying,
          speed: speed,
          sleepRemaining: sleepRemaining,
          sleepAtChapterEnd: sleepAtChapterEnd,
          onPreviousSentence: onPreviousSentence,
          onTogglePlayPause: onTogglePlayPause ?? () {},
          onNextSentence: onNextSentence,
          onSpeedSelected: onSpeedSelected ?? (_) {},
          onSleepAfter: onSleepAfter ?? (_) {},
          onSleepAtChapterEnd: onSleepAtChapterEnd,
          onSleepOff: onSleepOff ?? () {},
          onOpenVoices: onOpenVoices,
          onStop: onStop ?? () {},
          error: error,
          onRetry: onRetry,
        ),
      ),
    );

    testBothViewports(
      'lays out without overflow in playing and paused states',
      (tester, size) async {
        for (final playing in [true, false]) {
          await pumpAt(
            tester,
            bar(
              isPlaying: playing,
              sleepRemaining: playing ? const Duration(minutes: 15) : null,
              onPreviousSentence: () {},
              onNextSentence: () {},
              onSleepAtChapterEnd: () {},
              onOpenVoices: () {},
            ),
            size: size,
          );
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey('book_read_aloud_bar')),
            findsOneWidget,
          );
          expect(
            find.byIcon(playing ? QuarkIcons.pause : QuarkIcons.play_arrow),
            findsOneWidget,
          );
        }
      },
    );

    testWidgets('fires callbacks and emits documented keys', (tester) async {
      final events = <String>[];
      await pumpAt(
        tester,
        bar(
          onPreviousSentence: () => events.add('prev'),
          onTogglePlayPause: () => events.add('toggle'),
          onNextSentence: () => events.add('next'),
          onSpeedSelected: (s) => events.add('speed:$s'),
          onSleepAfter: (d) => events.add('sleep:${d.inMinutes}'),
          onSleepAtChapterEnd: () => events.add('sleep:chapter'),
          onOpenVoices: () => events.add('voices'),
          onStop: () => events.add('stop'),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('book_read_aloud_previous')));
      await tester.tap(
        find.byKey(const ValueKey('book_read_aloud_play_pause')),
      );
      await tester.tap(find.byKey(const ValueKey('book_read_aloud_next')));
      await tester.tap(find.byKey(const ValueKey('book_read_aloud_voice')));
      await tester.tap(find.byKey(const ValueKey('book_read_aloud_stop')));
      await tester.pump();

      // Open speed picker and choose 1.5x.
      await tester.tap(find.byKey(const ValueKey('book_read_aloud_speed')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playback_speed_1.5')));
      await tester.pumpAndSettle();

      // Open sleep timer menu and choose End of chapter.
      await tester.tap(find.byKey(const ValueKey('book_read_aloud_sleep')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music_sleep_chapter_end')));
      await tester.pumpAndSettle();

      expect(events, [
        'prev',
        'toggle',
        'next',
        'voices',
        'stop',
        'speed:1.5',
        'sleep:chapter',
      ]);
    });

    testWidgets('renders error message and retry button when supplied', (
      tester,
    ) async {
      var retried = false;
      await pumpAt(
        tester,
        bar(
          isPlaying: false,
          error: "Can't load the next chapter while offline.",
          onRetry: () => retried = true,
        ),
      );

      expect(
        find.byKey(const ValueKey('book_read_aloud_error')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('book_read_aloud_retry')));
      await tester.pump();
      expect(retried, isTrue);
    });

    testWidgets(
      'shows chapter badge and Turn off timer when sleepAtChapterEnd',
      (tester) async {
        var turnedOff = false;
        await pumpAt(
          tester,
          bar(
            sleepAtChapterEnd: true,
            onSleepAtChapterEnd: () {},
            onSleepOff: () => turnedOff = true,
          ),
        );
        expect(find.text('Chapter'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('book_read_aloud_sleep')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('music_sleep_off')));
        await tester.pumpAndSettle();
        expect(turnedOff, isTrue);
      },
    );

    testBothViewports('meets tap target guidelines', (tester, size) async {
      await pumpAt(
        tester,
        bar(
          onPreviousSentence: () {},
          onNextSentence: () {},
          onSleepAtChapterEnd: () {},
          onOpenVoices: () {},
        ),
        size: size,
      );
      await expectTapTargetGuidelines(tester);
    });

    testTextScales('holds together at large text scales', (tester, size) async {
      await pumpAt(
        tester,
        bar(
          speed: 1.75,
          sleepRemaining: const Duration(minutes: 30),
          onPreviousSentence: () {},
          onNextSentence: () {},
          onSleepAtChapterEnd: () {},
          onOpenVoices: () {},
        ),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });
  });

  /// Live word and sentence highlights and auto-follow in [QuarkBookView]
  /// (#4912): repaint-only highlight updates, sentence-only fallback when word
  /// range is null, and auto-follow in paged and scrolling modes honoring
  /// reduced motion.
  group('QuarkBookReadAloudHighlight', () {
    List<QuarkDocumentBlock> makeLongChapter(int paragraphCount) => [
      for (var i = 0; i < paragraphCount; i++)
        QuarkDocumentParagraph(
          runs: [
            QuarkDocumentRun(
              text:
                  'Paragraph $i tells of a long voyage across a calm grey sea '
                  'with steady wind filling every sail from morning until night.',
            ),
          ],
        ),
    ];

    testWidgets(
      'paints sentence and word highlights and supports sentence-only fallback',
      (tester) async {
        final highlight = ValueNotifier<BookReadAloudHighlight?>(null);
        addTearDown(highlight.dispose);

        final blocks = makeLongChapter(2);
        var buildCount = 0;

        await pumpAt(
          tester,
          Builder(
            builder: (context) {
              buildCount++;
              return QuarkBookView(
                chapterCount: 1,
                chapterBuilder: (_) => BookChapterLoaded(blocks),
                readAloudHighlight: highlight,
              );
            },
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();
        final buildsAfterMount = buildCount;

        // Sentence + word highlight updates through the repaint listenable without
        // rebuilding QuarkBookView.
        final sentenceRange = BookLocatorRange(
          start: const BookLocator(chapter: 0, block: 0, offset: 0),
          end: const BookLocator(chapter: 0, block: 0, offset: 40),
        );
        final wordRange = BookLocatorRange(
          start: const BookLocator(chapter: 0, block: 0, offset: 12),
          end: const BookLocator(chapter: 0, block: 0, offset: 17),
        );
        highlight.value = BookReadAloudHighlight(
          sentenceRange: sentenceRange,
          wordRange: wordRange,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(buildCount, buildsAfterMount);

        // Sentence-only fallback (wordRange == null) also repaints cleanly.
        highlight.value = BookReadAloudHighlight(sentenceRange: sentenceRange);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(buildCount, buildsAfterMount);
      },
    );

    testWidgets(
      'ensureLocatorVisible turns pages in paged mode under reduced motion',
      (tester) async {
        final controller = QuarkBookViewController();
        final blocks = makeLongChapter(30);
        BookLocator? reported;

        await pumpAt(
          tester,
          MediaQuery(
            data: const MediaQueryData(
              size: narrowViewport,
              disableAnimations: true,
            ),
            child: QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(blocks),
              mode: BookReadingMode.paged,
              controller: controller,
              onLocatorChanged: (loc) => reported = loc,
            ),
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        const farLocator = BookLocator(chapter: 0, block: 20, offset: 0);
        controller.ensureLocatorVisible(farLocator, reducedMotion: true);
        await tester.pumpAndSettle();
        expect(reported, isNotNull);
        expect(reported!.block, greaterThan(0));
      },
    );

    testWidgets('ensureLocatorVisible scrolls cleanly in scrolling mode', (
      tester,
    ) async {
      final controller = QuarkBookViewController();
      final blocks = makeLongChapter(30);

      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(blocks),
          mode: BookReadingMode.scrolling,
          controller: controller,
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();

      controller.ensureLocatorVisible(
        const BookLocator(chapter: 0, block: 18, offset: 0),
        reducedMotion: true,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Paragraph 18'), findsOneWidget);
    });
  });

  /// Voice picker sheet for Read Aloud (#4912): renders on-device voices,
  /// selection state, sample playback, Show all languages toggle, empty state,
  /// and system voice tip cleanly across narrow and wide viewports.
  group('QuarkBookReadAloudVoiceSheet', () {
    const sampleVoices = [
      ReadAloudVoiceItem(
        id: 'samantha',
        name: 'Samantha (Enhanced)',
        locale: 'en-US',
        detail: 'Enhanced',
      ),
      ReadAloudVoiceItem(id: 'daniel', name: 'Daniel', locale: 'en-GB'),
    ];

    Widget sheet({
      List<ReadAloudVoiceItem> voices = sampleVoices,
      String? selectedVoiceId = 'samantha',
      String? samplingVoiceId,
      bool showAllLanguages = false,
      ValueChanged<String>? onSelectVoice,
      ValueChanged<String>? onPlaySample,
      ValueChanged<bool>? onShowAllLanguagesChanged,
      VoidCallback? onClose,
      String? emptyMessage,
      String? systemVoiceTip =
          'More voices are available free in your device settings.',
    }) => Align(
      alignment: Alignment.bottomCenter,
      child: QuarkBookReadAloudVoiceSheet(
        voices: voices,
        selectedVoiceId: selectedVoiceId,
        samplingVoiceId: samplingVoiceId,
        showAllLanguages: showAllLanguages,
        onSelectVoice: onSelectVoice ?? (_) {},
        onPlaySample: onPlaySample,
        onShowAllLanguagesChanged: onShowAllLanguagesChanged,
        onClose: onClose ?? () {},
        emptyMessage: emptyMessage,
        systemVoiceTip: systemVoiceTip,
      ),
    );

    testBothViewports('lays out cleanly with voices and system tip', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        sheet(onPlaySample: (_) {}, onShowAllLanguagesChanged: (_) {}),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('book_read_aloud_voice_sheet')),
        findsOneWidget,
      );
      expect(find.text('Samantha (Enhanced)'), findsOneWidget);
      expect(find.text('Daniel'), findsOneWidget);
    });

    testWidgets('fires select, sample, toggle, and close callbacks', (
      tester,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        sheet(
          onSelectVoice: (id) => events.add('select:$id'),
          onPlaySample: (id) => events.add('sample:$id'),
          onShowAllLanguagesChanged: (v) => events.add('all:$v'),
          onClose: () => events.add('close'),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('book_read_aloud_voice_row_daniel')),
      );
      await tester.tap(
        find.byKey(const ValueKey('book_read_aloud_voice_sample_samantha')),
      );
      await tester.tap(
        find.byKey(const ValueKey('book_read_aloud_voice_show_all')),
      );
      await tester.tap(
        find.byKey(const ValueKey('book_read_aloud_voice_close')),
      );
      await tester.pump();

      expect(events, ['select:daniel', 'sample:samantha', 'all:true', 'close']);
    });

    testWidgets('renders empty state when no offline voices are available', (
      tester,
    ) async {
      await pumpAt(
        tester,
        sheet(
          voices: const [],
          emptyMessage: 'No offline voice is installed on this phone.',
        ),
      );
      expect(
        find.text('No offline voice is installed on this phone.'),
        findsOneWidget,
      );
    });

    testBothViewports('meets tap target guidelines', (tester, size) async {
      await pumpAt(
        tester,
        sheet(onPlaySample: (_) {}, onShowAllLanguagesChanged: (_) {}),
        size: size,
      );
      await expectTapTargetGuidelines(tester);
    });

    testTextScales('holds together at large text scales', (tester, size) async {
      await pumpAt(
        tester,
        sheet(onPlaySample: (_) {}, onShowAllLanguagesChanged: (_) {}),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });
  });
}

// cspell:ignore Moby Ishmael Queequeg Pequod noteref
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/utils/read_aloud_config.dart';
import 'package:quark/utils/read_aloud_plan.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  QuarkDocumentParagraph para(String text) =>
      QuarkDocumentParagraph(runs: [QuarkDocumentRun(text: text)]);

  group('BookManifest language metadata', () {
    test('parses trimmed BCP-47 language tag and defaults empty', () {
      final withLang = BookManifest.fromJson({
        'metadata': {'title': 'Moby-Dick', 'language': '  en-GB  '},
        'spine': [
          {'size': 100},
        ],
      });
      expect(withLang.language, 'en-GB');

      final missingLang = BookManifest.fromJson({
        'metadata': {'title': 'Untitled'},
        'spine': const [],
      });
      expect(missingLang.language, isEmpty);
    });
  });

  group('BookSpeechPlan sentence segmentation and punctuation', () {
    test('splits sentences on period, question, exclamation, and quotes', () {
      final plan = BookSpeechPlan.fromChapter(0, [
        para(
          'Call me Ishmael. "Where are we bound?" he asked! '
          'Indeed, we sailed on.',
        ),
      ]);

      expect(plan.sentences.map((s) => s.spokenText).toList(), [
        'Call me Ishmael.',
        '"Where are we bound?"',
        'he asked!',
        'Indeed, we sailed on.',
      ]);

      // Every sentence range slices back to the exact rendered substring.
      const source =
          'Call me Ishmael. "Where are we bound?" he asked! '
          'Indeed, we sailed on.';
      for (final sentence in plan.sentences) {
        expect(
          source.substring(
            sentence.range.start.offset,
            sentence.range.end.offset,
          ),
          sentence.spokenText,
        );
      }
    });

    test('never splits across abbreviations, initials, or decimals', () {
      final plan = BookSpeechPlan.fromChapter(0, [
        para(
          'Dr. Smith and Mrs. Jones met Prof. H. Melville in the U.S. '
          'at 3.14 p.m. on Jan. 5, e.g. near St. Paul. That was fine.',
        ),
      ]);

      expect(plan.sentences.map((s) => s.spokenText).toList(), [
        'Dr. Smith and Mrs. Jones met Prof. H. Melville in the U.S. '
            'at 3.14 p.m. on Jan. 5, e.g. near St. Paul.',
        'That was fine.',
      ]);
    });

    test('keeps mid-clause ellipsis attached when followed by lowercase', () {
      final plan = BookSpeechPlan.fromChapter(0, [
        para('Wait… what happened? Then it stopped… Finally we slept.'),
      ]);

      expect(plan.sentences.map((s) => s.spokenText).toList(), [
        'Wait… what happened?',
        'Then it stopped…',
        'Finally we slept.',
      ]);
    });

    test('soft-splits long Moby-Dick sentences past 350 characters', () {
      const longSentence =
          'Whenever I find myself growing grim about the mouth; whenever it is '
          'a damp, drizzly November in my soul; whenever I find myself '
          'involuntarily pausing before coffin warehouses, and bringing up the '
          'rear of every funeral I meet; and especially whenever my hypos get '
          'such an upper hand of me, that it requires a strong moral principle '
          'to prevent me from deliberately stepping into the street, and '
          'methodically knocking people\'s hats off—then, I account it high '
          'time to get to sea as soon as I can.';
      expect(longSentence.length, greaterThan(350));

      final plan = BookSpeechPlan.fromChapter(0, [para(longSentence)]);
      expect(plan.sentences.length, greaterThanOrEqualTo(2));
      for (final s in plan.sentences) {
        expect(s.spokenText.length, lessThanOrEqualTo(350));
        expect(
          longSentence.substring(s.range.start.offset, s.range.end.offset),
          s.spokenText,
        );
      }
    });
  });

  group('footnote marks and offsetMap alignment', () {
    test(
      'omits inline noteRef superscripts without drifting word highlights',
      () {
        // Rendered: "the whale1 was vast." (noteRef "1" sits at index 9..10)
        final block = QuarkDocumentParagraph(
          runs: const [
            QuarkDocumentRun(text: 'the whale'),
            QuarkDocumentRun(text: '1', superscript: true, noteRef: true),
            QuarkDocumentRun(text: ' was vast.'),
          ],
        );
        const rendered = 'the whale1 was vast.';

        final plan = BookSpeechPlan.fromChapter(2, [block]);
        expect(plan.sentences, hasLength(1));
        final sentence = plan.sentences.single;
        expect(sentence.spokenText, 'the whale was vast.');
        expect(sentence.range.start, const BookLocator(chapter: 2, block: 0));
        expect(
          sentence.range.end,
          const BookLocator(chapter: 2, block: 0, offset: rendered.length),
        );

        // Map "whale" (before noteRef) and "was" (after noteRef).
        final whaleStart = sentence.spokenText.indexOf('whale');
        final whaleRange = sentence.mapWordRange(whaleStart, whaleStart + 5)!;
        expect(
          rendered.substring(whaleRange.start.offset, whaleRange.end.offset),
          'whale',
        );

        final wasStart = sentence.spokenText.indexOf('was');
        final wasRange = sentence.mapWordRange(wasStart, wasStart + 3)!;
        expect(
          rendered.substring(wasRange.start.offset, wasRange.end.offset),
          'was',
        );

        final vastStart = sentence.spokenText.indexOf('vast');
        final vastRange = sentence.mapWordRange(vastStart, vastStart + 4)!;
        expect(
          rendered.substring(vastRange.start.offset, vastRange.end.offset),
          'vast',
        );
      },
    );

    test('skips footnote body blocks (block.note != null)', () {
      final plan = BookSpeechPlan.fromChapter(0, [
        para('Main text.'),
        const QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'Footnote body text.')],
          note: 'fn1',
        ),
        para('Next paragraph.'),
      ]);

      expect(plan.sentences.map((s) => s.spokenText).toList(), [
        'Main text.',
        'Next paragraph.',
      ]);
      expect(plan.sentences[1].block, 2);
    });
  });

  group('hyphenated words and soft hyphens', () {
    test(
      'preserves hyphenated compounds and maps sub-word or whole-word ranges',
      () {
        const rendered = 'A well-known twenty-one-gun salute rang out.';
        final plan = BookSpeechPlan.fromChapter(0, [para(rendered)]);
        final sentence = plan.sentences.single;
        expect(sentence.spokenText, rendered);

        final compoundStart = sentence.spokenText.indexOf('well-known');
        final range = sentence.mapWordRange(compoundStart, compoundStart + 10)!;
        expect(
          rendered.substring(range.start.offset, range.end.offset),
          'well-known',
        );
      },
    );

    test(
      'strips soft hyphens from speech while mapping rendered offsets accurately',
      () {
        const rendered = 'An extra\u00ADordinary voyage began.';
        final plan = BookSpeechPlan.fromChapter(0, [para(rendered)]);
        final sentence = plan.sentences.single;
        expect(sentence.spokenText, 'An extraordinary voyage began.');

        final wordStart = sentence.spokenText.indexOf('extraordinary');
        final wordRange = sentence.mapWordRange(
          wordStart,
          wordStart + 'extraordinary'.length,
        )!;
        expect(
          rendered.substring(wordRange.start.offset, wordRange.end.offset),
          'extra\u00ADordinary',
        );

        final voyageStart = sentence.spokenText.indexOf('voyage');
        final voyageRange = sentence.mapWordRange(
          voyageStart,
          voyageStart + 6,
        )!;
        expect(
          rendered.substring(voyageRange.start.offset, voyageRange.end.offset),
          'voyage',
        );
      },
    );
  });

  // cspell:disable
  group('RTL text (Arabic and Hebrew)', () {
    test('segments Arabic punctuation and maps logical UTF-16 word ranges', () {
      const rendered = 'مرحبا بالعالم. كيف حالك؟ أنا بخير!';
      final plan = BookSpeechPlan.fromChapter(0, [para(rendered)]);

      expect(plan.sentences.map((s) => s.spokenText).toList(), [
        'مرحبا بالعالم.',
        'كيف حالك؟',
        'أنا بخير!',
      ]);

      final second = plan.sentences[1];
      final wordStart = second.spokenText.indexOf('حالك');
      final wordRange = second.mapWordRange(wordStart, wordStart + 4)!;
      expect(
        rendered.substring(wordRange.start.offset, wordRange.end.offset),
        'حالك',
      );
    });

    test('handles Hebrew sentences and mixed BiDi runs accurately', () {
      const rendered = 'שלום עולם. Hello world! להתראות.';
      final plan = BookSpeechPlan.fromChapter(0, [para(rendered)]);

      expect(plan.sentences.map((s) => s.spokenText).toList(), [
        'שלום עולם.',
        'Hello world!',
        'להתראות.',
      ]);

      final first = plan.sentences.first;
      final wordStart = first.spokenText.indexOf('עולם');
      final wordRange = first.mapWordRange(wordStart, wordStart + 4)!;
      expect(
        rendered.substring(wordRange.start.offset, wordRange.end.offset),
        'עולם',
      );
    });

    test('soft-splits long Arabic sentences on Arabic comma or semicolon', () {
      final longArabic = List.filled(
        12,
        'هذه جملة عربية طويلة جداً،',
      ).join(' ');
      final plan = BookSpeechPlan.fromChapter(0, [
        para(longArabic),
      ], maxSentenceChars: 120);
      expect(plan.sentences.length, greaterThan(1));
      for (final s in plan.sentences) {
        expect(s.spokenText.length, lessThanOrEqualTo(120));
        expect(
          longArabic.substring(s.range.start.offset, s.range.end.offset),
          s.spokenText,
        );
      }
    });
  });

  // cspell:enable
  group('non-prose blocks and pauses', () {
    test('adds heading pauses, ordered list markers, and scene-break beats', () {
      final plan = BookSpeechPlan.fromChapter(1, const [
        QuarkDocumentHeading(
          level: 1,
          runs: [QuarkDocumentRun(text: 'Chapter 1')],
        ),
        QuarkDocumentListItem(
          ordered: true,
          level: 0,
          marker: '1.',
          runs: [QuarkDocumentRun(text: 'First item.')],
        ),
        QuarkDocumentListItem(
          ordered: false,
          level: 0,
          marker: '•',
          runs: [QuarkDocumentRun(text: 'Bullet item.')],
        ),
        QuarkDocumentSceneBreak(),
        QuarkDocumentOmitted(what: 'script'),
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'After the break.')],
        ),
      ]);

      expect(plan.sentences.map((s) => s.spokenText).toList(), [
        'Chapter 1',
        '1. First item.',
        'Bullet item.',
        'After the break.',
      ]);
      expect(
        plan.sentences[0].pauseBeforeMs,
        ReadAloudConfig.headingPauseBeforeMs,
      );
      expect(
        plan.sentences[0].pauseAfterMs,
        ReadAloudConfig.headingPauseAfterMs,
      );
      expect(
        plan.sentences[3].pauseBeforeMs,
        ReadAloudConfig.sceneBreakPauseMs,
      );

      // Word mapping in ordered list item skips the synthetic "1. " prefix and
      // maps "First" to block offset 0..5.
      final orderedSentence = plan.sentences[1];
      final firstStart = orderedSentence.spokenText.indexOf('First');
      final mapped = orderedSentence.mapWordRange(firstStart, firstStart + 5)!;
      expect(mapped.start.offset, 0);
      expect(mapped.end.offset, 5);
    });

    test(
      'speaks meaningful image alt text and skips filename-only alt text',
      () {
        final plan = BookSpeechPlan.fromChapter(0, const [
          QuarkDocumentImage(alt: 'fig01.jpg'),
          QuarkDocumentImage(alt: 'A wooden whaleboat on rough seas'),
        ]);

        expect(plan.sentences, hasLength(1));
        expect(
          plan.sentences.single.spokenText,
          'Picture: A wooden whaleboat on rough seas',
        );
        expect(plan.sentences.single.isAnnouncement, isTrue);
        expect(plan.sentences.single.mapWordRange(0, 5), isNull);
      },
    );

    test('reads small tables row by row and skips large tables', () {
      final smallTable = QuarkDocumentTable(
        rows: [
          QuarkDocumentTableRow(
            cells: [
              QuarkDocumentTableCell(
                colSpan: 1,
                rowSpan: 1,
                blocks: [para('Ship')],
              ),
              QuarkDocumentTableCell(
                colSpan: 1,
                rowSpan: 1,
                blocks: [para('Pequod')],
              ),
            ],
          ),
        ],
      );
      final largeTable = QuarkDocumentTable(
        rows: List.generate(
          15,
          (r) => QuarkDocumentTableRow(
            cells: [
              QuarkDocumentTableCell(
                colSpan: 1,
                rowSpan: 1,
                blocks: [para('Row $r')],
              ),
            ],
          ),
        ),
      );

      final plan = BookSpeechPlan.fromChapter(0, [smallTable, largeTable]);
      expect(plan.sentences.map((s) => s.spokenText).toList(), [
        'Ship',
        'Pequod',
        'Table skipped — tap to view',
      ]);
      expect(plan.sentences.every((s) => s.isAnnouncement), isTrue);
    });
  });

  group('sentenceIndexFor and iOS speech rate curve', () {
    test('resumes from any BookLocator inside a chapter', () {
      final plan = BookSpeechPlan.fromChapter(3, [
        para('First sentence. Second sentence.'),
        para('Third sentence.'),
      ]);

      expect(plan.sentenceIndexFor(const BookLocator(chapter: 3, block: 0)), 0);
      expect(
        plan.sentenceIndexFor(
          const BookLocator(chapter: 3, block: 0, offset: 18),
        ),
        1,
      );
      expect(plan.sentenceIndexFor(const BookLocator(chapter: 3, block: 1)), 2);
      expect(
        plan.sentenceIndexFor(
          const BookLocator(chapter: 3, block: 1, offset: 50),
        ),
        isNull,
      );
    });

    test('maps linear speed 0.5x–3.0x monotonically onto iOS rate range', () {
      var previous = 0.0;
      for (final speed in ReadAloudConfig.speeds) {
        final rate = ReadAloudConfig.iosSpeechRateFor(speed);
        expect(rate, greaterThan(previous));
        expect(rate, lessThan(0.9));
        previous = rate;
      }
      expect(ReadAloudConfig.iosSpeechRateFor(1.0), closeTo(0.50, 0.001));
    });
  });
}

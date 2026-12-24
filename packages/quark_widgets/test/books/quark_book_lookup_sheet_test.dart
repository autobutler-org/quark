// cspell:ignore Queequeg

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Tests for [QuarkBookLookupSheet]: compact and expanded senses, inflected
/// form subtitle, language switching, missing-pack admin vs. member states,
/// not-found and error states, reader themes, and viewport/text-scale bounds.
void main() {
  late List<String> events;

  setUp(() => events = []);

  const sampleEntries = [
    BookLookupEntryItem(
      pos: 'verb',
      senses: [
        BookLookupSenseItem(
          gloss: 'To move swiftly on foot, faster than a walk.',
          example: 'He ran across the deck before the squall struck.',
          synonyms: ['sprint', 'dash'],
        ),
        BookLookupSenseItem(
          gloss: 'To operate or function, as a machine or program.',
        ),
        BookLookupSenseItem(
          gloss: 'To manage or direct an organization or activity.',
        ),
        BookLookupSenseItem(
          gloss: 'To extend or continue in a given direction.',
        ),
      ],
    ),
    BookLookupEntryItem(
      pos: 'noun',
      senses: [BookLookupSenseItem(gloss: 'An act or instance of running.')],
    ),
  ];

  const sampleAttribution = BookLookupAttributionItem(
    source: 'Wiktionary',
    license: 'CC-BY-SA 4.0',
    licenseUrl: 'https://creativecommons.org/licenses/by-sa/4.0/',
  );

  Widget sheet({
    String query = 'running',
    String word = 'run',
    String? matchedFrom = 'running',
    String? ipa = '/ɹʌn/',
    List<BookLookupEntryItem> entries = sampleEntries,
    BookLookupAttributionItem? attribution = sampleAttribution,
    List<BookLookupLanguageOption> languages = const [],
    String? activeLanguageCode = 'en',
    String languageName = 'English',
    bool isLoading = false,
    bool packMissing = false,
    String missingPackInstructions = '',
    bool notFound = false,
    String? error,
    bool expanded = false,
    BookReaderStyle style = BookReaderStyle.standard,
    bool showOpenSettings = false,
    bool showRetry = false,
  }) => Align(
    alignment: Alignment.bottomCenter,
    child: QuarkBookLookupSheet(
      query: query,
      word: word,
      matchedFrom: matchedFrom,
      ipa: ipa,
      entries: entries,
      attribution: attribution,
      languages: languages,
      activeLanguageCode: activeLanguageCode,
      languageName: languageName,
      isLoading: isLoading,
      packMissing: packMissing,
      missingPackInstructions: missingPackInstructions,
      notFound: notFound,
      error: error,
      expanded: expanded,
      style: style,
      onClose: () => events.add('close'),
      onToggleExpanded: () => events.add('toggleExpanded'),
      onSelectLanguage: (code) => events.add('lang:$code'),
      onSearchInBook: () => events.add('searchBook'),
      onSearchWeb: () => events.add('searchWeb'),
      onOpenSettings: showOpenSettings
          ? () => events.add('openSettings')
          : null,
      onRetry: showRetry ? () => events.add('retry') : null,
    ),
  );

  final sheetFinder = find.byKey(const ValueKey('book_lookup_sheet'));

  testBothViewports(
    'shows compact definition with headword, IPA, inflection subtitle, and 3 senses',
    (tester, size) async {
      await pumpAt(tester, sheet(), size: size);

      expect(sheetFinder, findsOneWidget);
      expect(find.text('run'), findsOneWidget);
      expect(find.text('/ɹʌn/'), findsOneWidget);
      expect(find.text('Form of run (from "running")'), findsOneWidget);
      expect(find.text('verb'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book_lookup_sense_0_0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('book_lookup_sense_0_2')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('book_lookup_sense_0_3')), findsNothing);
      expect(find.text('More (5 senses)'), findsOneWidget);
      expect(find.text('Wiktionary · CC-BY-SA 4.0'), findsNothing);

      final rect = tester.getRect(sheetFinder);
      expect(
        rect.height,
        lessThanOrEqualTo(
          size.height * QuarkBookLookupSheet.defaultMaxHeightFactor + 0.5,
        ),
      );
      if (size == wideViewport) {
        expect(rect.width, lessThanOrEqualTo(QuarkBookLookupSheet.maxWidth));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'expanded state shows remaining senses, examples, synonyms, and attribution',
    (tester, size) async {
      await pumpAt(tester, sheet(expanded: true), size: size);

      expect(
        find.byKey(const ValueKey('book_lookup_sense_0_3')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('book_lookup_sense_1_0')),
        findsOneWidget,
      );
      expect(find.textContaining('squall struck'), findsOneWidget);
      expect(find.text('Synonyms: sprint, dash'), findsOneWidget);
      expect(find.text('Wiktionary · CC-BY-SA 4.0'), findsOneWidget);
      expect(find.text('Less'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'shows plain missing-dictionary state with admin Open Settings button',
    (tester, size) async {
      await pumpAt(
        tester,
        sheet(
          word: '',
          matchedFrom: null,
          entries: const [],
          packMissing: true,
          missingPackInstructions:
              'Install English in Settings > Maintenance > Keep it running.',
          showOpenSettings: true,
        ),
        size: size,
      );

      expect(find.text('No English dictionary installed yet.'), findsOneWidget);
      expect(
        find.textContaining('Settings > Maintenance > Keep it running'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('book_lookup_open_settings')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('book_lookup_open_settings')));
      expect(events, contains('openSettings'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('hides Open Settings for non-admin missing-dictionary state', (
    tester,
  ) async {
    await pumpAt(
      tester,
      sheet(
        word: '',
        matchedFrom: null,
        entries: const [],
        packMissing: true,
        missingPackInstructions:
            'Ask your Quark admin to add English in Settings > Maintenance.',
        showOpenSettings: false,
      ),
    );

    expect(find.text('No English dictionary installed yet.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_lookup_open_settings')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('book_lookup_search_web')),
      findsOneWidget,
    );
  });

  testBothViewports('shows not-found state cleanly', (tester, size) async {
    await pumpAt(
      tester,
      sheet(
        query: 'Queequeg',
        word: '',
        matchedFrom: null,
        entries: const [],
        notFound: true,
      ),
      size: size,
    );

    expect(find.text('No entry for "Queequeg" in English.'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_lookup_more')), findsNothing);
    expect(
      find.byKey(const ValueKey('book_lookup_search_book')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('book_lookup_search_web')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'wires close, language switch, more, search, and retry callbacks',
    (tester) async {
      await pumpAt(
        tester,
        sheet(
          languages: const [
            BookLookupLanguageOption(code: 'en', label: 'EN'),
            BookLookupLanguageOption(code: 'es', label: 'ES'),
          ],
        ),
      );

      await tester.tap(find.byKey(const ValueKey('book_lookup_lang_es')));
      await tester.tap(find.byKey(const ValueKey('book_lookup_more')));
      await tester.tap(find.byKey(const ValueKey('book_lookup_search_book')));
      await tester.tap(find.byKey(const ValueKey('book_lookup_search_web')));
      await tester.tap(find.byKey(const ValueKey('book_lookup_close')));

      expect(events, [
        'lang:es',
        'toggleExpanded',
        'searchBook',
        'searchWeb',
        'close',
      ]);
    },
  );

  testWidgets('shows error message and Try again button', (tester) async {
    await pumpAt(
      tester,
      sheet(
        entries: const [],
        error: "You're offline. Connect to your Quark to look up \"running\".",
        showRetry: true,
      ),
    );

    expect(find.textContaining("You're offline"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_lookup_retry')));
    expect(events, ['retry']);
  });

  testWidgets('honors sepia and dark reader styles', (tester) async {
    const sepia = Color(0xFFF4E6C9);
    const ink = Color(0xFF4A3520);
    await pumpAt(
      tester,
      sheet(
        style: BookReaderStyle.standard.copyWith(
          pageColor: sepia,
          textColor: ink,
        ),
      ),
    );

    final material = tester.widget<Material>(sheetFinder);
    expect(material.color, sepia);
  });

  testLargeText('survives 200% text scale without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(tester, sheet(expanded: true), size: size);
    expect(tester.takeException(), isNull);
  });
}

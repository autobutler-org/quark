// cspell:ignore laufen
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/book_lookup_controller.dart';
import 'package:quark/models/book_lookup_models.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  BookLookupResponseData foundRun({String lang = 'en'}) =>
      BookLookupResponseData(
        found: true,
        packMissing: false,
        query: 'running',
        lang: lang,
        word: 'run',
        matchedFrom: 'running',
        ipa: '/ɹʌn/',
        entries: const [
          BookLookupEntryItem(
            pos: 'verb',
            senses: [
              BookLookupSenseItem(
                gloss: 'To move swiftly on foot, faster than a walk.',
              ),
            ],
          ),
        ],
        attribution: const BookLookupAttributionItem(
          source: 'Wiktionary (via Kaikki.org)',
          license: 'CC-BY-SA 4.0',
          licenseUrl: 'https://creativecommons.org/licenses/by-sa/4.0/',
        ),
        installedLanguages: const ['en', 'es'],
      );

  test(
    'resolves book language, caches repeat lookups, and toggles expansion',
    () async {
      final calls = <(String, String?)>[];
      final controller = BookLookupController(
        lookup: ({required String word, String? lang}) async {
          calls.add((word, lang));
          return foundRun(lang: lang ?? 'en');
        },
        isAdmin: () => true,
        deviceLanguageCode: () => 'fr',
        spinnerDelay: Duration.zero,
      );
      addTearDown(controller.dispose);

      await controller.openLookup('“running,”¹', bookLanguage: 'en-US');

      expect(controller.isOpen, isTrue);
      expect(controller.query, 'running');
      expect(controller.activeLang, 'en');
      expect(controller.result?.word, 'run');
      expect(controller.result?.matchedFrom, 'running');
      expect(calls, [('running', 'en')]);

      // Second lookup of the same word in the same language uses the session cache.
      await controller.openLookup('running', bookLanguage: 'en-US');
      expect(calls.length, 1);

      // Toggling expanded updates state cleanly.
      expect(controller.expanded, isFalse);
      controller.toggleExpanded();
      expect(controller.expanded, isTrue);

      // Switching language remembers the reader's manual choice for the session.
      await controller.selectLanguage('es');
      expect(controller.activeLang, 'es');
      expect(calls.last, ('running', 'es'));

      await controller.openLookup('whale', bookLanguage: 'en-US');
      expect(calls.last, ('whale', 'es'));
    },
  );

  test('falls back to device locale when book declares no language', () async {
    String? requestedLang;
    final controller = BookLookupController(
      lookup: ({required String word, String? lang}) async {
        requestedLang = lang;
        return BookLookupResponseData(
          found: false,
          packMissing: true,
          query: word,
          lang: lang ?? 'en',
        );
      },
      isAdmin: () => false,
      deviceLanguageCode: () => 'de-DE',
      spinnerDelay: Duration.zero,
    );
    addTearDown(controller.dispose);

    await controller.openLookup('laufen');
    expect(requestedLang, 'de');
    expect(controller.result?.packMissing, isTrue);
    expect(controller.isAdminUser, isFalse);
    expect(
      controller.missingPackInstructions,
      contains('Ask your Quark admin'),
    );
  });

  test('captures errors and retries cleanly without cache', () async {
    var attempts = 0;
    final controller = BookLookupController(
      lookup: ({required String word, String? lang}) async {
        attempts++;
        if (attempts == 1) throw Exception('temporary failure');
        return foundRun();
      },
      isAdmin: () => true,
      deviceLanguageCode: () => 'en',
      spinnerDelay: Duration.zero,
    );
    addTearDown(controller.dispose);

    await controller.openLookup('running');
    expect(controller.error, isNotNull);
    expect(controller.result, isNull);

    await controller.retry();
    expect(controller.error, isNull);
    expect(controller.result?.word, 'run');
    expect(attempts, 2);
  });

  test('closing cancels stale in-flight lookup responses', () async {
    final completer = Completer<BookLookupResponseData>();
    final controller = BookLookupController(
      lookup: ({required String word, String? lang}) => completer.future,
      isAdmin: () => true,
      deviceLanguageCode: () => 'en',
      spinnerDelay: const Duration(milliseconds: 200),
    );
    addTearDown(controller.dispose);

    final pending = controller.openLookup('whale');
    expect(controller.isOpen, isTrue);
    expect(controller.showSpinner, isFalse);

    controller.close();
    expect(controller.isOpen, isFalse);

    completer.complete(foundRun());
    await pending;
    expect(controller.isOpen, isFalse);
    expect(controller.result, isNull);
  });
}

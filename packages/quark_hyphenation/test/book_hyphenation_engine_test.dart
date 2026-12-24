// cspell:ignore Donaudampfschifffahrt Donaudampfschiff internationalisation extraordinario straordinario desenvolvimento ontwikkeling międzynarodowy undervisning underholdning kansainvälinen міжнародний університет Bokmål phen ation tion ciate dampf schiff fahrt straor mento ning дний speare's tury
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_hyphenation/quark_hyphenation.dart';

/// Loads a bundled pattern file directly from disk so pure-Dart tests exercise
/// the real `hyph-utf8` dictionaries shipped in `assets/patterns/`.
BookHyphenationEngine loadDiskEngine(BookHyphenationLanguage language) {
  final pat = File('assets/patterns/${language.id}.pat.txt').readAsStringSync();
  final hypFile = File('assets/patterns/${language.id}.hyp.txt');
  final hyp = hypFile.existsSync() ? hypFile.readAsStringSync() : null;
  return BookHyphenationEngine.parse(
    languageId: language.id,
    patternsText: pat,
    exceptionsText: hyp,
    leftMin: language.leftMin,
    rightMin: language.rightMin,
  );
}

String visibleHyphens(String s) => s.replaceAll(bookSoftHyphen, '-');

void main() {
  group('BookHyphenationLanguage.resolve', () {
    test('resolves all supported BCP-47 tags and regional variants', () {
      expect(
        BookHyphenationLanguage.resolve('en-US'),
        BookHyphenationLanguage.enUs,
      );
      expect(
        BookHyphenationLanguage.resolve('en_CA'),
        BookHyphenationLanguage.enUs,
      );
      expect(
        BookHyphenationLanguage.resolve('en-GB'),
        BookHyphenationLanguage.enGb,
      );
      expect(
        BookHyphenationLanguage.resolve('en-AU'),
        BookHyphenationLanguage.enGb,
      );
      expect(
        BookHyphenationLanguage.resolve('en-Latn-GB'),
        BookHyphenationLanguage.enGb,
      );
      expect(
        BookHyphenationLanguage.resolve('en', deviceCountryCode: 'GB'),
        BookHyphenationLanguage.enGb,
      );
      expect(
        BookHyphenationLanguage.resolve('en', deviceCountryCode: 'US'),
        BookHyphenationLanguage.enUs,
      );
      expect(
        BookHyphenationLanguage.resolve('en'),
        BookHyphenationLanguage.enUs,
      );
      expect(
        BookHyphenationLanguage.resolve('de'),
        BookHyphenationLanguage.de1996,
      );
      expect(
        BookHyphenationLanguage.resolve('de-AT'),
        BookHyphenationLanguage.de1996,
      );
      expect(
        BookHyphenationLanguage.resolve('fr-CA'),
        BookHyphenationLanguage.fr,
      );
      expect(
        BookHyphenationLanguage.resolve('es-MX'),
        BookHyphenationLanguage.es,
      );
      expect(
        BookHyphenationLanguage.resolve('it-IT'),
        BookHyphenationLanguage.it,
      );
      expect(
        BookHyphenationLanguage.resolve('pt-BR'),
        BookHyphenationLanguage.pt,
      );
      expect(
        BookHyphenationLanguage.resolve('nl-BE'),
        BookHyphenationLanguage.nl,
      );
      expect(
        BookHyphenationLanguage.resolve('pl-PL'),
        BookHyphenationLanguage.pl,
      );
      expect(
        BookHyphenationLanguage.resolve('da-DK'),
        BookHyphenationLanguage.da,
      );
      expect(
        BookHyphenationLanguage.resolve('nb-NO'),
        BookHyphenationLanguage.nb,
      );
      expect(BookHyphenationLanguage.resolve('no'), BookHyphenationLanguage.nb);
      expect(
        BookHyphenationLanguage.resolve('fi-FI'),
        BookHyphenationLanguage.fi,
      );
      expect(
        BookHyphenationLanguage.resolve('uk-UA'),
        BookHyphenationLanguage.uk,
      );
    });

    test('returns null for missing, undetermined, or unsupported tags', () {
      for (final tag in [
        null,
        '',
        '   ',
        'und',
        'mul',
        'ja',
        'zh-Hans',
        'ko',
        'ar',
        'he',
        'th',
        'cs', // excluded GPL
        'hu', // excluded MPL/GPL
        'ru', // deferred LPPL
      ]) {
        expect(
          BookHyphenationLanguage.resolve(tag),
          isNull,
          reason: 'tag "$tag" should not resolve to a hyphenation dictionary',
        );
      }
    });
  });

  group('BookHyphenationEngine real words across all 13 bundled languages', () {
    test('every supported language ships its pattern and exception files', () {
      for (final lang in BookHyphenationLanguage.supported) {
        final pat = File('assets/patterns/${lang.id}.pat.txt');
        expect(pat.existsSync(), isTrue, reason: '${pat.path} missing');
        if (lang.hasExceptions) {
          final hyp = File('assets/patterns/${lang.id}.hyp.txt');
          expect(hyp.existsSync(), isTrue, reason: '${hyp.path} missing');
        }
      }
    });

    final samples = <BookHyphenationLanguage, Map<String, String>>{
      BookHyphenationLanguage.enUs: {
        'understanding': 'un-der-stand-ing',
        'hyphenation': 'hy-phen-ation',
        'encyclopedia': 'en-cy-clo-pe-dia',
        'internationalization': 'in-ter-na-tion-al-iza-tion',
        'Understanding': 'Un-der-stand-ing',
        'as-so-ciate': 'as-so-ciate', // literal hard hyphens stay intact
        'associate': 'as-so-ciate', // from en-us.hyp.txt exception table
      },
      BookHyphenationLanguage.enGb: {
        'understanding': 'un-der-stand-ing',
        // UK etymological hyphenation differs from US ("en-cy-clo-pe-dia").
        'encyclopedia': 'en-cyc-lo-pe-dia',
        'internationalisation': 'in-ter-na-tion-al-isa-tion',
      },
      BookHyphenationLanguage.de1996: {
        'Donaudampfschifffahrt': 'Do-nau-dampf-schiff-fahrt',
      },
      BookHyphenationLanguage.fr: {
        'internationalisation': 'in-ter-na-tio-na-li-sa-tion',
      },
      BookHyphenationLanguage.es: {'extraordinario': 'ex-tra-or-di-na-rio'},
      BookHyphenationLanguage.it: {'straordinario': 'straor-di-na-rio'},
      BookHyphenationLanguage.pt: {'desenvolvimento': 'de-sen-vol-vi-mento'},
      BookHyphenationLanguage.nl: {'ontwikkeling': 'ont-wik-ke-ling'},
      BookHyphenationLanguage.pl: {'międzynarodowy': 'mię-dzy-na-ro-do-wy'},
      BookHyphenationLanguage.da: {'undervisning': 'un-der-vis-ning'},
      BookHyphenationLanguage.nb: {'underholdning': 'un-der-hold-ning'},
      BookHyphenationLanguage.fi: {'kansainvälinen': 'kan-sain-vä-li-nen'},
      BookHyphenationLanguage.uk: {
        'міжнародний': 'між-на-ро-дний',
        'університет': 'уні-вер-си-тет',
      },
    };

    for (final entry in samples.entries) {
      final lang = entry.key;
      test('hyphenates real ${lang.name} (${lang.id}) words', () {
        final engine = loadDiskEngine(lang);
        for (final wordEntry in entry.value.entries) {
          final input = wordEntry.key;
          final expected = wordEntry.value;
          final actual = visibleHyphens(engine.hyphenateText(input));
          expect(
            actual,
            expected,
            reason: '${lang.id} failed on "$input" -> "$actual"',
          );
        }
      });
    }
  });

  group('BookHyphenationEngine typographic hygiene', () {
    late BookHyphenationEngine enUs;

    setUpAll(() {
      enUs = loadDiskEngine(BookHyphenationLanguage.enUs);
    });

    test('hyphenates hard-hyphenated compounds per component cleanly', () {
      expect(
        visibleHyphens(enUs.hyphenateText('anti-inflammatory')),
        'anti-in-flam-ma-tory',
      );
      expect(
        visibleHyphens(enUs.hyphenateText('well-known self-hosted')),
        'well-known self-hosted',
      );
      expect(
        visibleHyphens(enUs.hyphenateText('extra\u2010ordinary')),
        'ex-tra\u2010or-di-nary',
      );
      // Never inserts a soft hyphen immediately adjacent to a hard hyphen.
      final compound = enUs.hyphenateText('counter-revolutionaries');
      expect(compound.contains('-$bookSoftHyphen'), isFalse);
      expect(compound.contains('$bookSoftHyphen-'), isFalse);
      expect(compound.contains(bookSoftHyphen), isTrue);
    });

    test('preserves publisher-authored soft hyphens without stacking', () {
      const publisherWord = 'en${bookSoftHyphen}cyclopedia';
      expect(enUs.hyphenateText(publisherWord), publisherWord);
    });

    test('skips URLs, domains, email addresses, and file paths', () {
      for (final token in [
        'https://example.com/internationalization',
        '(https://example.org/encyclopedia).',
        'www.internationalization.org/guide',
        'reader@internationalization.example',
        'example.com',
        '/usr/local/internationalization',
        r'C:\Books\Internationalization.epub',
      ]) {
        expect(
          enUs.hyphenateText(token),
          token,
          reason: 'should not hyphenate "$token"',
        );
      }
    });

    test('skips numbers and alphanumeric words while allowing em-dashes', () {
      for (final token in [
        '123456789',
        '20th',
        'COVID19',
        'B2B',
        '3.14159',
        'v2.10.4',
      ]) {
        expect(
          enUs.hyphenateText(token),
          token,
          reason: 'should not hyphenate "$token"',
        );
      }
      expect(
        visibleHyphens(enUs.hyphenateText('1984\u2014understanding')),
        '1984\u2014un-der-stand-ing',
      );
    });

    test('skips ALL-CAPS acronyms and short words', () {
      for (final token in ['NASA', 'UNESCO', 'INTERNATIONAL', 'book', 'read']) {
        expect(enUs.hyphenateText(token), token);
      }
    });

    test('never breaks adjacent to apostrophes', () {
      expect(enUs.hyphenateText("don't"), "don't");
      expect(enUs.hyphenateText('don\u2019t'), 'don\u2019t');
      final shakespeare = enUs.hyphenateText("Shakespeare's");
      expect(shakespeare.contains("'$bookSoftHyphen"), isFalse);
      expect(shakespeare.contains("$bookSoftHyphen'"), isFalse);
      expect(visibleHyphens(shakespeare), "Shake-speare's");

      final fr = loadDiskEngine(BookHyphenationLanguage.fr);
      final elided = fr.hyphenateText("l'internationalisation");
      expect(elided.contains("'$bookSoftHyphen"), isFalse);
      expect(elided.contains("$bookSoftHyphen'"), isFalse);
      expect(visibleHyphens(elided), "l'in-ter-na-tio-na-li-sa-tion");
    });

    test('handles mixed prose sentences cleanly', () {
      const sentence =
          'Read https://example.com/internationalization or email '
          'NASA@example.org about 20th-century anti-inflammatory '
          'understanding.';
      expect(
        visibleHyphens(enUs.hyphenateText(sentence)),
        'Read https://example.com/internationalization or email '
        'NASA@example.org about 20th-cen-tury anti-in-flam-ma-tory '
        'un-der-stand-ing.',
      );
    });

    test('word cache stays bounded by maxCacheEntries', () {
      final tiny = BookHyphenationEngine.parse(
        languageId: 'en-us',
        patternsText: File('assets/patterns/en-us.pat.txt').readAsStringSync(),
        leftMin: 2,
        rightMin: 3,
        maxCacheEntries: 4,
      );
      for (final word in [
        'understanding',
        'encyclopedia',
        'hyphenation',
        'international',
        'programming',
        'extraordinary',
      ]) {
        tiny.breakOffsetsForWord(word);
        expect(tiny.cacheSize, lessThanOrEqualTo(4));
      }
    });
  });

  group('BookHyphenationRegistry lazy LRU loading', () {
    test(
      'loads lazily, deduplicates concurrent loads, and evicts LRU',
      () async {
        final loadCounts = <String, int>{};
        final pendingEn = Completer<String>();
        final registry = BookHyphenationRegistry(
          maxLoadedLanguages: 2,
          loadAsset: (path) async {
            loadCounts[path] = (loadCounts[path] ?? 0) + 1;
            if (path.endsWith('en-us.pat.txt')) {
              return pendingEn.future;
            }
            final fileName = path.split('/').last;
            return File('assets/patterns/$fileName').readAsStringSync();
          },
        );

        // Nothing loaded at startup.
        expect(registry.loadedLanguageIds, isEmpty);

        // Two concurrent calls share one asset read.
        final f1 = registry.load(BookHyphenationLanguage.enUs);
        final f2 = registry.load(BookHyphenationLanguage.enUs);
        pendingEn.complete(
          File('assets/patterns/en-us.pat.txt').readAsStringSync(),
        );
        final engines = await Future.wait([f1, f2]);
        expect(identical(engines[0], engines[1]), isTrue);
        expect(loadCounts[BookHyphenationLanguage.enUs.patternsAsset], 1);
        expect(registry.loadedLanguageIds, ['en-us']);

        // Load French (cache: en-us, fr), touch en-us (cache: fr, en-us),
        // then load Spanish -> evicts fr (cache: en-us, es).
        await registry.load(BookHyphenationLanguage.fr);
        expect(registry.cached(BookHyphenationLanguage.enUs), isNotNull);
        await registry.load(BookHyphenationLanguage.es);
        expect(registry.loadedLanguageIds, ['en-us', 'es']);
        expect(registry.cached(BookHyphenationLanguage.fr), isNull);

        // Unsupported tags return null without loading any asset.
        expect(await registry.loadForTag('ja'), isNull);
        expect(await registry.loadForTag(''), isNull);
      },
    );

    test('retries after a transient asset load error', () async {
      var attempts = 0;
      final registry = BookHyphenationRegistry(
        loadAsset: (path) async {
          attempts++;
          if (attempts == 1) throw StateError('transient');
          final fileName = path.split('/').last;
          return File('assets/patterns/$fileName').readAsStringSync();
        },
      );

      await expectLater(
        registry.load(BookHyphenationLanguage.it),
        throwsStateError,
      );
      final engine = await registry.load(BookHyphenationLanguage.it);
      expect(engine.languageId, 'it');
      expect(attempts, 2);
    });
  });

  group('Performance on a long chapter', () {
    test('builds tries and hyphenates a 25,000-word chapter quickly', () {
      // Build en-us and de-1996 (largest bundled dictionary) tries.
      final buildWatch = Stopwatch()..start();
      final enUs = loadDiskEngine(BookHyphenationLanguage.enUs);
      final enBuildMs = buildWatch.elapsedMilliseconds;

      buildWatch
        ..reset()
        ..start();
      final de = loadDiskEngine(BookHyphenationLanguage.de1996);
      final deBuildMs = buildWatch.elapsedMilliseconds;
      expect(de.hyphenateWord('Donaudampfschifffahrt'), isNotEmpty);

      // Construct a 254-block, ~25,000-word chapter matching Moby-Dick
      // spine[3] dimensions (254 blocks, ~24k words, diverse vocabulary).
      const vocabulary = [
        'understanding',
        'leviathan',
        'encyclopedia',
        'internationalization',
        'extraordinary',
        'circumstances',
        'uncomfortable',
        'philosophical',
        'contemplation',
        'navigation',
        'destination',
        'magnificent',
        'perpendicular',
        'consideration',
        'imagination',
        'astonishment',
        'melancholy',
        'communication',
        'responsibility',
        'determination',
        'anti-inflammatory',
        'self-confident',
        'https://example.com/internationalization',
        'whaling',
        'harpooner',
        'forecastles',
        'quarterdeck',
        'chronometer',
        'longitude',
        'hemisphere',
      ];
      final blocks = List<String>.generate(254, (b) {
        final buf = StringBuffer();
        for (var w = 0; w < 100; w++) {
          if (w > 0) buf.write(' ');
          final base = vocabulary[(b * 7 + w * 3) % vocabulary.length];
          // Add distinct inflected variants to exercise ~2,000+ unique lookups.
          if (w % 11 == 0 && !base.contains('://') && !base.contains('-')) {
            buf.write('${base}s');
          } else {
            buf.write(base);
          }
        }
        return buf.toString();
      });

      // Cold pass (populates word cache).
      final coldWatch = Stopwatch()..start();
      var totalBreaks = 0;
      for (final block in blocks) {
        totalBreaks += enUs.breakOffsetsForText(block).length;
      }
      coldWatch.stop();

      // Warm pass (subsequent chapters in the same book).
      final warmWatch = Stopwatch()..start();
      for (final block in blocks) {
        enUs.breakOffsetsForText(block);
      }
      warmWatch.stop();

      expect(totalBreaks, greaterThan(40000));
      // Generous CI bounds so even slow debug runners stay flake-free while
      // catching any algorithmic regression (e.g. O(N^2) scans).
      expect(
        enBuildMs,
        lessThan(500),
        reason: 'en-us trie build took ${enBuildMs}ms',
      );
      expect(
        deBuildMs,
        lessThan(2000),
        reason: 'de-1996 trie build took ${deBuildMs}ms',
      );
      expect(
        coldWatch.elapsedMilliseconds,
        lessThan(1000),
        reason: 'cold 25k-word chapter took ${coldWatch.elapsedMilliseconds}ms',
      );
      expect(
        warmWatch.elapsedMilliseconds,
        lessThan(500),
        reason: 'warm 25k-word chapter took ${warmWatch.elapsedMilliseconds}ms',
      );
    });
  });
}

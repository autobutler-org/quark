// cspell:ignore Moby whal
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/book_manifest.dart';
import 'package:quark/utils/book_lookup_normalize.dart';
import 'package:quark/utils/error_text.dart';

void main() {
  group('cleanBookLookupSelection', () {
    test(
      'strips outer quotes, punctuation, soft hyphens, and superscripts',
      () {
        expect(cleanBookLookupSelection('“whaling,”¹'), 'whaling');
        expect(cleanBookLookupSelection(' « café » '), 'café');
        expect(cleanBookLookupSelection('whal\u00ADing'), 'whaling');
        expect(cleanBookLookupSelection('Captain’s'), "Captain's");
        expect(cleanBookLookupSelection("whalers'"), "whalers'");
        expect(cleanBookLookupSelection("'whalers'"), 'whalers');
        expect(cleanBookLookupSelection('  make   up  '), 'make up');
      },
    );
  });

  group('canLookUpBookSelection', () {
    test('accepts 1 to 4 words up to 60 characters', () {
      expect(canLookUpBookSelection('whale'), isTrue);
      expect(canLookUpBookSelection('well-known'), isTrue);
      expect(canLookUpBookSelection('give in'), isTrue);
      expect(canLookUpBookSelection("make up one's mind"), isTrue);
    });

    test('rejects empty, 5+ words, or over 60 characters', () {
      expect(canLookUpBookSelection('   “”¹  '), isFalse);
      expect(canLookUpBookSelection('one two three four five'), isFalse);
      expect(canLookUpBookSelection('a' * 61), isFalse);
    });
  });

  group('normalizeBookLookupLang & bookLookupLanguageName', () {
    test('normalizes BCP-47 and ISO-639-2 codes', () {
      expect(normalizeBookLookupLang('en-US'), 'en');
      expect(normalizeBookLookupLang('en_GB'), 'en');
      expect(normalizeBookLookupLang('eng'), 'en');
      expect(normalizeBookLookupLang('pt-BR'), 'pt');
      expect(normalizeBookLookupLang('zh-Hant'), 'zh');
      expect(normalizeBookLookupLang('fra'), 'fr');
      expect(normalizeBookLookupLang('deu'), 'de');
      expect(normalizeBookLookupLang('123'), '');
      expect(normalizeBookLookupLang(null), '');
    });

    test('returns plain-English display names', () {
      expect(bookLookupLanguageName('en'), 'English');
      expect(bookLookupLanguageName('es-MX'), 'Spanish');
      expect(bookLookupLanguageName('fr'), 'French');
      expect(bookLookupLanguageName('xx'), 'XX');
    });

    test('differentiates admin and member missing-pack instructions', () {
      final adminCopy = bookLookupMissingPackInstructions(
        languageName: 'English',
        isAdmin: true,
      );
      final memberCopy = bookLookupMissingPackInstructions(
        languageName: 'English',
        isAdmin: false,
      );
      expect(adminCopy, contains('Settings > Maintenance > Keep it running'));
      expect(memberCopy, contains('Ask your Quark admin'));
    });
  });

  group('BookManifest.language', () {
    test('parses metadata.language from manifest JSON', () {
      final manifest = BookManifest.fromJson({
        'metadata': {'title': 'Moby-Dick', 'language': 'en-US'},
        'spine': [
          {'size': 1200},
        ],
      });
      expect(manifest.language, 'en-US');
    });
  });

  group('Errors.bookLookup', () {
    test('uses offline wording when the Quark cannot be reached', () {
      final clientMsg = Errors.bookLookup(
        http.ClientException('Failed host lookup'),
        word: 'whaling',
      );
      expect(
        clientMsg,
        "You're offline. Connect to your Quark to look up \"whaling\".",
      );

      final timeoutMsg = Errors.bookLookup(
        TimeoutException('timed out'),
        word: 'whaling',
      );
      expect(
        timeoutMsg,
        "You're offline. Connect to your Quark to look up \"whaling\".",
      );
    });
  });
}
